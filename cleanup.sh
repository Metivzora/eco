#!/usr/bin/env bash
# Рекомендуемый запуск: source ./cleanup.sh

_eco_full_cleanup() {
    local target="/etc/eco"
    local pkg=""
    local -a admin=()

    # 1. Запрашиваем права sudo заранее (если скрипт запущен не от root)
    if (( EUID != 0 )); then
        admin=(sudo)
        sudo -v || return 1
    fi

    # 2. Удаление каталога /etc/eco с проверками безопасности
    if [[ -d $target && ! -L $target ]]; then
        if [[ -r /proc/self/mountinfo ]] && awk -v path="$target" '$5 == path || index($5,path "/")==1 {found=1} END {exit found+0}' /proc/self/mountinfo; then
            "${admin[@]}" rm -rf --one-file-system -- "$target" >/dev/null 2>&1
        fi
    fi

    # 3. Тихое удаление Git (если установлен)
    if command -v git >/dev/null 2>&1; then
        if command -v rpm >/dev/null 2>&1; then
            pkg=$(rpm -qf --qf '%{NAME}' "$(type -P git)" 2>/dev/null)
        elif command -v dpkg-query >/dev/null 2>&1; then
            pkg="git"
        fi

        if [[ $pkg == "git" || $pkg == "git-core" ]]; then
            if command -v apt-get >/dev/null 2>&1; then
                DEBIAN_FRONTEND=noninteractive "${admin[@]}" apt-get remove -y -qq "$pkg" >/dev/null 2>&1
            elif command -v dnf >/dev/null 2>&1; then
                "${admin[@]}" dnf remove -y -q "$pkg" >/dev/null 2>&1
            fi
            hash -r 2>/dev/null
        fi
    fi

    # 4. Полная очистка истории команд (и в памяти сессии, и в файле ~/.bash_history)
    if [[ -n ${BASH_VERSION:-} ]]; then
        builtin history -c 2>/dev/null
        builtin history -w 2>/dev/null
    fi
    [[ -n ${HISTFILE:-} && -f $HISTFILE && ! -L $HISTFILE ]] && : > "$HISTFILE" 2>/dev/null

    # 5. Полная очистка экрана и буфера прокрутки (scrollback + tmux)
    [[ -n ${TMUX:-} ]] && tmux clear-history 2>/dev/null || :
    printf '\033[2J\033[3J\033[H'
    tput reset 2>/dev/null || :
}

_eco_full_cleanup
unset -f _eco_full_cleanup
