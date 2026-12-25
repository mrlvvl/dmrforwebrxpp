#!/bin/bash
# =============================================================================
#  install-mbelib-patch.sh
#  Исправление mbelib (программный AMBE-вокодер драйвера softmbe в codecserver), правило "B":
#    кадр AMBE 3600x2450 (DMR, YSF DN) повторяется вместо декодирования, если
#      - всего исправлено больше 4 бит, или
#      - хотя бы один из двух блоков Голея (23,12) исправлен на пределе (3 бита).
#    Было: повтор при любых >3 исправленных битах.
#  Прежнее правило выбрасывало правильно исправленные кадры (2+2 бита) -> разрывы звука
#  через одночастотный ретранслятор SFR; полностью отключать защиту нельзя, т.к. кадры
#  с исправлением "на пределе" часто исправлены неверно -> неразборчивая речь.
#
#  Заменяется ТОЛЬКО файл libmbe.so.1.x. Резервная копия и restore.sh создаются автоматически.
#
#  Использование:  sudo bash install-mbelib-patch.sh
#                  sudo bash install-mbelib-patch.sh --build-only
#                  sudo bash install-mbelib-patch.sh --allow-security-updates
# =============================================================================
set -euo pipefail

RULE="*errs2 > 4 || *errs >= 3 || (*errs2 - *errs) >= 3"
BUILD_ONLY=0
ALLOW_SEC=0
for arg in "$@"; do
    case "$arg" in
        --build-only) BUILD_ONLY=1 ;;
        --allow-security-updates) ALLOW_SEC=1 ;;
        *) echo "Неизвестный параметр: $arg"; exit 1 ;;
    esac
done
if [ $BUILD_ONLY -eq 0 ] && [ "$EUID" -ne 0 ]; then echo "Запустите через sudo"; exit 1; fi

# ---------- 1. Где установлен libmbe ----------
if [ $BUILD_ONLY -eq 0 ]; then
    dpkg-query -W -f='${Status}' libmbe1 2>/dev/null | grep -q "install ok installed" || { echo "Пакет libmbe1 не установлен"; exit 1; }
    LIB=$(dpkg -L libmbe1 | grep -E '/libmbe\.so\.[0-9]+(\.[0-9]+)+$' | while read f; do [ -L "$f" ] || echo "$f"; done | head -1)
    [ -n "$LIB" ] && [ -f "$LIB" ] || { echo "Не найден файл libmbe.so"; exit 1; }
    echo "+ Библиотека: $LIB"
fi

# ---------- 2. Резервная копия ----------
if [ $BUILD_ONLY -eq 0 ]; then
    BK=/root/mbelib-backup-$(date +%Y%m%d-%H%M%S)
    mkdir -p "$BK"
    cp -a "$LIB" "$BK/"
    md5sum "$LIB" > "$BK/md5-original.txt"
    cat > "$BK/restore.sh" <<EOF_RESTORE
#!/bin/bash
set -e
[ "\$EUID" -eq 0 ] || { echo "Запустите через sudo"; exit 1; }
install -m 644 "$BK/$(basename "$LIB")" "$LIB"
ldconfig
systemctl restart codecserver
systemctl restart openwebrx
md5sum -c "$BK/md5-original.txt" && echo "Исходный mbelib восстановлен."
EOF_RESTORE
    chmod +x "$BK/restore.sh"
    echo "+ Резервная копия: $BK"
    echo "+ Откат:           sudo bash $BK/restore.sh"
fi

# ---------- 3. Зависимости ----------
DEPS="git cmake build-essential binutils"
ADDED=""
if [ $BUILD_ONLY -eq 0 ]; then
    for p in $DEPS; do dpkg-query -W -f='${Status}' "$p" 2>/dev/null | grep -q "install ok installed" || ADDED="$ADDED $p"; done
    if [ -n "$ADDED" ]; then
        apt-get update -qq
        SIM=$(LC_ALL=C apt-get install -s -y --no-install-recommends $ADDED)
        CHANGED=$(echo "$SIM" | grep -E '^(Inst [^ ]+ \[|Remv )' || true)
        if [ -n "$CHANGED" ] && [ $ALLOW_SEC -eq 1 ]; then
            BAD=$(echo "$CHANGED" | grep -vE '^Inst [^ ]+ \[.*noble-security' || true)
            [ -z "$BAD" ] && CHANGED=""
        fi
        if [ -n "$CHANGED" ]; then
            echo "!!! Для установки зависимостей apt хочет изменить уже установленные пакеты:"
            echo "$CHANGED"
            echo "Ничего не меняю. (только обновления безопасности -> запустите с --allow-security-updates)"
            exit 1
        fi
        echo "+ Временно устанавливаю:$ADDED"
        if [ $ALLOW_SEC -eq 1 ]; then apt-get install -y --no-install-recommends $ADDED
        else apt-get install -y --no-install-recommends --no-upgrade $ADDED; fi
    fi
fi

# ---------- 4. Сборка ----------
WORK=$(mktemp -d /tmp/mbelib-patch.XXXXXX)
trap 'rm -rf "$WORK"' EXIT
git clone -q https://github.com/szechyjs/mbelib.git "$WORK/mbelib"
cd "$WORK/mbelib"
N=$(grep -c 'else if (\*errs2 > 3)' ambe3600x2450.c || true)
[ "$N" = "1" ] || { echo "!!! Не найдено ожидаемое место в ambe3600x2450.c (найдено: $N). Ничего не меняю."; exit 1; }
sed -i "s/else if (\*errs2 > 3)/else if ($RULE)/" ambe3600x2450.c
grep -q "errs >= 3" ambe3600x2450.c || { echo "!!! Правка не применилась"; exit 1; }
echo "+ Правило повтора кадра AMBE 3600x2450: ($RULE)"
mkdir build && cd build
cmake .. -DCMAKE_BUILD_TYPE=Release -DCMAKE_SKIP_RPATH=ON >/dev/null
make -j"$(nproc)" mbe-shared >/dev/null
NEW=$(find "$WORK/mbelib/build" -name 'libmbe.so.*' -type f | head -1)
[ -f "$NEW" ] || { echo "Сборка не дала библиотеку"; exit 1; }
echo "+ Собрано: $(basename "$NEW")"

if [ $BUILD_ONLY -eq 1 ]; then cp "$NEW" /tmp/ && echo "Готово (только сборка): /tmp/$(basename "$NEW")"; exit 0; fi

# ---------- 5. Проверки совместимости ----------
if [ "$(readelf -d "$LIB" | grep SONAME)" != "$(readelf -d "$NEW" | grep SONAME)" ]; then
    echo "!!! SONAME отличается, ничего не меняю"; exit 1
fi
MISSING_SYMS=$(comm -23 <(nm -D --defined-only "$LIB" | awk '{print $3}' | sort -u) <(nm -D --defined-only "$NEW" | awk '{print $3}' | sort -u))
if [ -n "$MISSING_SYMS" ]; then echo "!!! В новой библиотеке нет символов:"; echo "$MISSING_SYMS" | head; exit 1; fi
echo "+ Проверка совместимости пройдена"

# ---------- 6. Замена ----------
install -m 644 "$NEW" "$LIB"
ldconfig
systemctl restart codecserver
sleep 2
systemctl restart openwebrx
sleep 3
if systemctl is-active --quiet codecserver && systemctl is-active --quiet openwebrx; then
    echo "+ codecserver и openwebrx запущены"
else
    echo "!!! Службы не стартовали, откат"; bash "$BK/restore.sh"; exit 1
fi

if [ -n "$ADDED" ]; then apt-get remove -y --purge $ADDED >/dev/null || true; fi
md5sum "$LIB" > "$BK/md5-patched.txt"
echo
echo "Готово. Откат: sudo bash $BK/restore.sh"
