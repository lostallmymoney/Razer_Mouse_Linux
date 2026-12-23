#!/bin/sh

cleanup() {
    stty sane 2>/dev/null || true
}

abort_install() {
    printf "\n\033[0;31mInstallation aborted.\033[0m\n" >&2
    cleanup
    exit "$1"
}

on_interrupt() {
    printf "\n\033[0;31mInterrupted by user.\033[0m\n" >&2
    abort_install 130
}

trap on_interrupt INT
trap cleanup EXIT

if [ "$(id -u)" = "0" ]; then
    printf "This script must not be executed as root\n"
    abort_install 1
fi

sudo systemctl disable naga >/dev/null 2>&1
sudo systemctl stop naga >/dev/null 2>&1
sudo sh src/nagaKillroot.sh >/dev/null

# If a previous install is present, run its uninstaller first so no
# stale files, rules or service config survive into this install.
# User settings in ~/.naga/nagaSettings.txt are kept by the uninstaller.
if [ -f /usr/local/bin/Naga_Linux/nagaUninstall.sh ]; then
    printf "Previous install detected, running its uninstaller...\n"
    sh /usr/local/bin/Naga_Linux/nagaUninstall.sh --keep-extension
    # The uninstaller deletes Naga_Linux from a detached process, since
    # it is deleting the folder it runs from. Wait for it to finish so
    # it can't delete the files this install is about to copy.
    while [ -d /usr/local/bin/Naga_Linux ]; do
        sleep 0.1
    done
fi

printf "Copying files...\n"

sudo mkdir -p /usr/local/bin/Naga_Linux

sudo cp -f ./src/nagaKillroot.sh /usr/local/bin/Naga_Linux/
sudo chmod 755 /usr/local/bin/Naga_Linux/nagaKillroot.sh

sudo cp -f ./src/nagaServerCatcher.sh /usr/local/bin/Naga_Linux/
sudo chmod 755 /usr/local/bin/Naga_Linux/nagaServerCatcher.sh

sudo cp -f ./src/nagaUninstall.sh /usr/local/bin/Naga_Linux/
sudo chmod 755 /usr/local/bin/Naga_Linux/nagaUninstall.sh
sudo groupadd -f razerInputGroup

WAYLANDTYPE=false

# Compiler selection: --clang anywhere in the args switches the build to clang++.
# The session arg (X11/wayland) is also picked up anywhere, so order doesn't matter.
# With no explicit compiler flag, g++ is tried first and clang++ is the fallback.
# NAGA_CXX reaches the sub-installers through the environment.
NAGA_CXX=g++
compiler_explicit=""
install_session=""
for arg in "$@"; do
    case "$arg" in
        --clang) NAGA_CXX=clang++; compiler_explicit=1 ;;
        X11 | x11) install_session=x11 ;;
        Wayland | wayland) install_session=wayland ;;
    esac
done
export NAGA_CXX

get_asset() {
    asset_key="$1"
    awk -F= -v key="$asset_key" '$1 == key { print substr($0, index($0, "=") + 1); exit }' ./src/nagaAssets.txt
}

mkdir -p ~/.naga
if [ ! -f ~/.naga/nagaSettings.txt ]; then
    {
        printf '%s\n' "nagaEditCommand=sudo nano \$nagaConfigFile"
        printf '%s\n' 'notification_enabled=true'
        printf '%s\n' 'notification_disappear=true'
        printf '%s\n' 'notification_timeout=1000'
        printf '%s\n' "nagaNotifyCommand=notify-send -a Naga \"\$notifyOptions\" \"\$notifyStatus: \$profileName\""
        printf '%s\n' 'notification_icon='
        printf '%s\n' 'notification_icon_base64='
        printf 'notification_icon_gzip_base64=%s\n' "$(get_asset razer_mouse_linux_default_icon)"
    } > ~/.naga/nagaSettings.txt
else
    insert_missing_setting() {
        setting_name="$1"
        setting_line="$2"

        if ! grep -Eq "^[[:space:]]*${setting_name}[[:space:]]*=" ~/.naga/nagaSettings.txt; then
            if grep -Eq '^[[:space:]]*nagaNotifyCommand[[:space:]]*=' ~/.naga/nagaSettings.txt; then
                sudo sed -i "/^[[:space:]]*nagaNotifyCommand[[:space:]]*=/i\\$setting_line" ~/.naga/nagaSettings.txt
            else
                printf '%s\n' "$setting_line" | sudo tee -a ~/.naga/nagaSettings.txt >/dev/null
            fi
        fi
    }

    insert_missing_asset_setting() {
        setting_name="$1"
        asset_key="$2"
        if grep -Eq "^[[:space:]]*${setting_name}[[:space:]]*=" ~/.naga/nagaSettings.txt; then
            return
        fi

        {
            printf '%s=' "$setting_name"
            get_asset "$asset_key"
            printf '\n'
        } | sudo tee -a ~/.naga/nagaSettings.txt >/dev/null
    }

    insert_missing_setting 'nagaEditCommand' "nagaEditCommand=sudo nano \$nagaConfigFile"
    insert_missing_setting 'notification_enabled' 'notification_enabled=true'
    insert_missing_setting 'notification_disappear' 'notification_disappear=true'
    insert_missing_setting 'notification_timeout' 'notification_timeout=1000'
    insert_missing_setting 'notification_icon' 'notification_icon='
    insert_missing_setting 'notification_icon_base64' 'notification_icon_base64='
    insert_missing_asset_setting 'notification_icon_gzip_base64' 'razer_mouse_linux_default_icon'
    insert_missing_setting 'nagaNotifyCommand' "nagaNotifyCommand=notify-send -a Naga \"\$notifyOptions\" \"\$notifyStatus: \$profileName\""
fi
sudo chown "root:root" ~/.naga/nagaSettings.txt

check_connectivity() {
    ping -c 1 -W 2 8.8.8.8 >/dev/null 2>&1 && return 0
    command -v nslookup >/dev/null 2>&1 && nslookup google.com >/dev/null 2>&1 && return 0
    command -v nc >/dev/null 2>&1 && nc -z 8.8.8.8 53 >/dev/null 2>&1 && return 0
    return 1
}

warn_connectivity() {
    if ! check_connectivity; then
        printf "\033[0;33mWarning: No internet connection detected. Installation may fail.\033[0m\n"
        printf "Press ENTER to continue without internet or Ctrl+C to abort... "
        # shellcheck disable=SC2034
        read -r _
    fi
}

printf "Installing requirements...\n"

# Udev rule for Razer input devices (side/extra buttons)
sudo sh -c '> /etc/udev/rules.d/80-naga.rules'
printf 'KERNEL=="event[0-9]*",SUBSYSTEM=="input", ATTRS{idVendor}=="1532", GROUP="razerInputGroup", MODE="0660"' | sudo tee /etc/udev/rules.d/80-naga.rules >/dev/null

warn_connectivity

run_sub_install() {
    script_path="$1"
    if ! sh "$script_path"; then
        printf "\033[0;31mFailed while running %s.\033[0m\n" "$script_path" >&2
        abort_install 1
    fi
}

# Tries g++ first, falls back to clang++ if the build fails.
# An explicit --clang is honored directly with no fallback.
run_with_compiler_fallback() {
    script_path="$1"
    if [ -z "$compiler_explicit" ]; then
        export NAGA_CXX=g++
        if sh "$script_path"; then
            return 0
        fi
        printf "\033[0;33mg++ build failed, falling back to clang++...\033[0m\n"
        export NAGA_CXX=clang++
    fi
    run_sub_install "$script_path"
}

case "$install_session" in
x11)
    run_with_compiler_fallback ./src/_installX11.sh
    naga_binary=nagaX11
    ;;
wayland)
    run_with_compiler_fallback ./src/_installWayland.sh
    naga_binary=nagaWayland
    ;;
*)
    # shellcheck disable=SC2046
    if [ "$(loginctl show-session $(loginctl | grep "$(whoami)" | awk '{print $1}') | grep -c "Type=wayland")" -ne 0 ]; then
        WAYLANDTYPE=true
        run_with_compiler_fallback ./src/_installWayland.sh
        naga_binary=nagaWayland
    else
        run_with_compiler_fallback ./src/_installX11.sh
        naga_binary=nagaX11
    fi
    ;;
esac

# `naga` is a symlink to the installed executable, so it works from any
# shell or script, not just interactive bash.
sudo ln -sf "/usr/local/bin/$naga_binary" /usr/local/bin/naga
if [ -f ~/.bash_aliases ]; then
    sed -i '/alias naga=/d' ~/.bash_aliases
fi

# Add naga.service config lines
sudo cp -f ./src/naga.service /etc/systemd/system/naga.service

env | tee ~/.naga/envSetup >/dev/null
grep -qF 'env | tee ~/.naga/envSetup' ~/.profile || printf '\n%s\n' 'env | tee ~/.naga/envSetup > /dev/null' | tee -a ~/.profile >/dev/null
grep -qF '( sudo -n systemctl start naga > /dev/null 2>&1 || true ) &' ~/.profile || printf '\n%s\n' '( sudo -n systemctl start naga > /dev/null 2>&1 || true ) &' | tee -a ~/.profile >/dev/null

printf "Environment=DISPLAY=%s\n" "$DISPLAY" | sudo tee -a /etc/systemd/system/naga.service >/dev/null
printf "User=%s\n" "$USER" | sudo tee -a /etc/systemd/system/naga.service >/dev/null
printf "EnvironmentFile=/home/%s/.naga/envSetup\n" "$USER" | sudo tee -a /etc/systemd/system/naga.service >/dev/null
printf "WorkingDirectory=%s" "~" | sudo tee -a /etc/systemd/system/naga.service >/dev/null

sudo udevadm control --reload-rules && sudo udevadm trigger

sleep 0.5

# Add sudoers.d drop-in for passwordless systemctl start naga (best practice)
sudo rm -f /etc/sudoers.d/naga 2>/dev/null

printf '%s\n' '# Allow systemctl start naga without password for the current user' | sudo tee /etc/sudoers.d/naga >/dev/null
printf '%s\n' "$USER ALL=(ALL) NOPASSWD: /usr/bin/systemctl start naga" | sudo tee -a /etc/sudoers.d/naga >/dev/null
printf '%s\n' "$USER ALL=(ALL) NOPASSWD: /usr/bin/systemctl restart naga" | sudo tee -a /etc/sudoers.d/naga >/dev/null
printf '%s\n' "$USER ALL=(ALL) NOPASSWD: /usr/bin/systemctl stop naga" | sudo tee -a /etc/sudoers.d/naga >/dev/null
printf '%s\n' "$USER ALL=(ALL) NOPASSWD: /usr/bin/systemctl enable naga" | sudo tee -a /etc/sudoers.d/naga >/dev/null
printf '%s\n' "$USER ALL=(ALL) NOPASSWD: /usr/bin/systemctl disable naga" | sudo tee -a /etc/sudoers.d/naga >/dev/null

sudo chmod 0440 /etc/sudoers.d/naga
printf '%s\n' 'Added /etc/sudoers.d/naga for passwordless systemctl start naga.'
sudo visudo -c

sudo systemctl enable naga
sudo systemctl restart naga

printf "\033[0;32mService started !\nStop with naga service stop\nStart with naga service start\033[0m\n"
printf "Star the repo here 😁 :\n"
printf "\033[0;35mhttps://github.com/lostallmymoney/Razer_Mouse_Linux\033[0m\n\n"

(setsid xdg-open https://github.com/lostallmymoney/Razer_Mouse_Linux >/dev/null 2>&1) &
# True when the Focus Class Fetcher extension is already loaded in the
# running shell, so no relog is needed for auto profiles.
fetcher_active() {
    uuid="focus-class-fetcher@lostallmymoney"
    if command -v gnome-extensions >/dev/null 2>&1; then
        if gnome-extensions show "$uuid" 2>/dev/null | grep -qi "state: *active"; then
            return 0
        fi
    fi
    runtime_dir="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
    [ -d "$runtime_dir/focusClassFetcher" ]
}

if [ "$WAYLANDTYPE" = true ]; then
    if fetcher_active; then
        printf "\033[0;32mFocus Class Fetcher is already running, no relog needed.\033[0m\n"
    else
        printf "\033[0;31mRELOGGING NECESSARY (for auto profiles.. Press ctrl+c to skip) \033[0m\n"
        printf "Press ENTER to log out (reboot)..."
        # shellcheck disable=SC2034
        read -r _
        sudo pkill -HUP -u "$USER"
    fi
fi
