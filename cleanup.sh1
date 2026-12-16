#!/usr/bin/env bash
# Запуск в текущем интерактивном Bash: source ./cleanup.sh
if [ -z "${BASH_VERSION:-}" ]; then
    echo 'Нужен Bash. Используй source ./cleanup.sh'
    exit 2
fi
if [[ ${BASH_SOURCE[0]} == "$0" || $- != *i* ]]; then
    echo 'В интерактивном Bash выполни source ./cleanup.sh'
    return 2 2>/dev/null || exit 2
fi

eco_cleanup_main() {
    local mode=${1:-preview} answer pkg='' line n i
    local HISTTIMEFORMAT='' 
    local -a ids=() admin=()
    local pattern='^[[:space:]]*([0-9]+)[* ]+[[:space:]]*(sudo[[:space:]]+)?(/usr/bin/|/bin/)?(cat|less|more|head|tail|tac|nl|bat|git[[:space:]]+clone)([[:space:]]|$)'
    case "$mode" in
        preview|--apply) ;;
        *) echo 'Допустимый параметр --apply'; return 2 ;;
    esac
    if [[ ! -o history || -z ${HISTFILE:-} || -L $HISTFILE || ( -e $HISTFILE && ! -f $HISTFILE ) ]]; then
        echo 'Проверь настройки истории Bash и HISTFILE.'; return 1
    fi
    if (( EUID != 0 )); then admin=(sudo); fi
    if command -v git >/dev/null; then
        if command -v rpm >/dev/null; then
            pkg=$(rpm -qf --qf '%{NAME}' "$(type -P git)") || return 1
        elif command -v dpkg-query >/dev/null; then
            pkg=git
        else
            echo 'Не удалось определить пакет Git.'; return 1
        fi
        case "$pkg" in
            git|git-core) ;;
            *) echo "Неожиданный пакет $pkg. Остановка."; return 1 ;;
        esac
    fi
    printf 'Удаление /etc/eco со всем содержимым. Пакет Git: %s\n' "${pkg:-не найден}"
    echo 'Записи текущей истории Bash для удаления:'
    while IFS= read -r line; do
        if [[ $line =~ $pattern ]]; then
            n=${BASH_REMATCH[1]}
            ids+=("$n")
            printf '%s\n' "$line"
        fi
    done < <(builtin history)
    printf 'Всего записей: %d\n' "${#ids[@]}"
    if [[ $mode != --apply ]]; then
        echo 'Предпросмотр. Для выполнения: source ./cleanup.sh --apply'
        return 0
    fi
    read -r -p 'Для удаления введи DELETE: ' answer || return 1
    [[ $answer == DELETE ]] || { echo 'Отменено'; return 0; }
    if [[ -n $pkg ]]; then
        if command -v apt-get >/dev/null; then
            "${admin[@]}" apt-get remove "$pkg" || return 1
        elif command -v dnf >/dev/null; then
            "${admin[@]}" dnf remove "$pkg" || return 1
        else
            echo 'Нет apt-get или dnf.'; return 1
        fi
        hash -r
        if command -v git >/dev/null; then echo 'Git всё ещё доступен. Остановка.'; return 1; fi
    fi
    "${admin[@]}" rm -rf --one-file-system -- /etc/eco || return 1
    clear || :
    if (( ${#ids[@]} )); then
        for ((i=${#ids[@]}-1; i>=0; i--)); do
            builtin history -d "${ids[i]}" || return 1
        done
        builtin history -w || return 1
    fi
    echo 'Готово.'
}
if eco_cleanup_main "$@"; then
    unset -f eco_cleanup_main
else
    unset -f eco_cleanup_main
    return 1
fi
