#!/usr/bin/env bash
# Запуск строго через: source ./cleanup.sh

# Проверяем, что скрипт запущен через source в интерактивном Bash
if [ -z "${BASH_VERSION:-}" ] || [[ ${BASH_SOURCE[0]} == "$0" || $- != *i* ]]; then
    return 2 2>/dev/null || exit 2
fi

_eco_silent_cleanup() {
    local target="/etc/eco"
    local HISTTIMEFORMAT=""
    local pkg="" line n i
    local -a ids=() admin=()

    # Регулярное выражение: старые команды просмотра + git clone + вызовы самого чистильщика
    local pattern='^[[:space:]]*([0-9]+)[* ]+[[:space:]]*(sudo[[:space:]]+|source[[:space:]]+|\.[[:space:]]+|bash[[:space:]]+)?(/usr/bin/|/bin/|\./)?(cat|less|more|head|tail|tac|nl|bat|git[[:space:]]+clone|cleanup(-lab)?\.sh)([[:space:]]|$)'

    (( EUID != 0 )) && admin=(sudo)

    # 1. Безопасное удаление /etc/eco (проверки из первого скрипта)
    if [[ -d $target && ! -L $target ]]; then
        if [[ -r /proc/self/mountinfo ]] && awk -v path="$target" '$5 == path || index($5,path "/")==1 {found=1} END {exit found+0}' /proc/self/mountinfo; then
            "${admin[@]}" rm -rf --one-file-system -- "$target" >/dev/null 2>&1
        fi
    fi

    # 2. Тихое удаление Git без подтверждений (-y / -q)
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

    # 3. Поиск и удаление записей из текущей сессии history и файла истории
    if [[ -o history && -n ${HISTFILE:-} && -f $HISTFILE && ! -L $HISTFILE ]]; then
        while IFS= read -r line; do
            if [[ $line =~ $pattern ]]; then
                ids+=("${BASH_REMATCH[1]}")
            fi
        done < <(builtin history)

        if (( ${#ids[@]} )); then
            for ((i=${#ids[@]}-1; i>=0; i--)); do
                builtin history -d "${ids[i]}" 2>/dev/null
            done
            builtin history -w 2>/dev/null
        fi
    fi

    # 4. Полная очистка экрана И буфера прокрутки (scrollback)
    printf '\033[2J\033[3J\033[H'
    tput reset 2>/dev/null || :
}

_eco_silent_cleanup
unset -f _eco_silent_cleanup
