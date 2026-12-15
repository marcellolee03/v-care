#!/bin/bash
set -u

INSTALL_ROOT="/opt/coldfusion8"
QUARANTINE="${INSTALL_ROOT}/.remediation-disabled"
LIST="/tmp/.fckeditor-removal-list.$$"

mkdir -p "${QUARANTINE}" >/dev/null 2>&1 || true
: > "${LIST}"

for root in "${INSTALL_ROOT}" /var/www /srv /usr/local /home; do
    [ -d "${root}" ] || continue
    find "${root}" \
        \( -path "${QUARANTINE}" -o -path "${QUARANTINE}/*" \) -prune -o \
        -iname 'FCKeditor' -print0 >> "${LIST}" 2>/dev/null
done

if [ -s "${LIST}" ]; then
    while IFS= read -r -d '' path; do
        [ -e "${path}" ] || [ -L "${path}" ] || continue

        rel="${path#/}"
        dest="${QUARANTINE}/${rel}"
        mkdir -p "$(dirname "${dest}")" 2>/dev/null || true

        if [ -e "${dest}" ] || [ -L "${dest}" ]; then
            dest="${dest}.$$"
        fi

        if ! mv -- "${path}" "${dest}" 2>/dev/null; then
            if ! mv -- "${path}" "${path}.disabled.$$" 2>/dev/null; then
                chmod -R a-rwx -- "${path}" 2>/dev/null || true
            fi
        fi
    done < "${LIST}"
fi

rm -f "${LIST}" 2>/dev/null || true

exit 0