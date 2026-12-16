#!/usr/bin/env bash
# Запуск строго через: source ./cleanup.sh

_eco_root_cleanup() {
    local target="/etc/eco"
    local pkg="" line num cmd i
    local -a ids=()
    local HISTTIMEFORMAT=""

    # 1. Безопасное удаление каталога /etc/eco
    if [[ -d $target && ! -L $target ]]; then
        if [[ -r /proc/self/mountinfo ]] && awk -v path="$target" '$5 == path || index($5,path "/")==1 {found=1} END {exit found+0}' /proc/self/mountinfo; then
            rm -rf --one-file-system -- "$target" >/dev/null 2>&1
        fi
    fi

    # 2. Тихое удаление Git
    if command -v git >/dev/null 2>&1; then
        if command -v rpm >/dev/null 2>&1; then
            pkg=$(rpm -qf --qf '%{NAME}' "$(type -P git)" 2>/dev/null)
        elif command -v dpkg-query >/dev/null 2>&1; then
            pkg="git"
        fi

        if [[ $pkg == "git" || $pkg == "git-core" ]]; then
            if command -v apt-get >/dev/null 2>&1; then
                DEBIAN_FRONTEND=noninteractive apt-get remove -y -qq "$pkg" >/dev/null 2>&1
            elif command -v dnf >/dev/null 2>&1; then
                dnf remove -y -q "$pkg" >/dev/null 2>&1
            fi
            hash -r 2>/dev/null
        fi
    fi

    # 3. Точечная зачистка history (включая bash, sh, source, ./скрипты, eco, git/guit, просмотрщики, редакторы)
    local pattern='(eco|g[u]?it|cleanup|cat|less|more|head|tail|tac|nl|bat|wget|curl|nano|vim?|grep|find|tree|chmod|chown|cd[[:space:]]+\.\.|(^|[[:space:];&|])(/usr/bin/|/bin/)?(ba)?sh([[:space:]]|$)|(^|[[:space:];&|])(source|\.)[[:space:]]+|\./[^[:space:]]+\.sh)'

    if [[ -n ${BASH_VERSION:-} && -o history ]]; then
        builtin history -r 2>/dev/null

        while IFS= read -r line; do
            if [[ $line =~ ^[[:space:]]*([0-9]+)[*[:space:]]+(.*)$ ]]; then
                num="${BASH_REMATCH[1]}"
                cmd="${BASH_REMATCH[2]}"
                if [[ $cmd =~ $pattern ]]; then
                    ids+=("$num")
                fi
            fi
        done < <(builtin history)

        if (( ${#ids[@]} )); then
            for ((i=${#ids[@]}-1; i>=0; i--)); do
                builtin history -d "${ids[i]}" 2>/dev/null
            done
        fi

        builtin history -d -1 2>/dev/null || builtin history -d $((HISTCMD-1)) 2>/dev/null
        builtin history -w 2>/dev/null
    fi

    # 4. Очистка экрана и скроллбэка
    [[ -n ${TMUX:-} ]] && tmux clear-history 2>/dev/null || :
    printf '\033[2J\033[3J\033[H'
    tput reset 2>/dev/null || :
}

_eco_root_cleanup
unset -f _eco_root_cleanup
