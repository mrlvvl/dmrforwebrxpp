#!/bin/bash
# =============================================================================
#  install-dmr-patch.sh
#  Патч DMR-декодера digiham (OpenWebRX+), версия 10:
#    * приём одиночных станций без репитера (MS-sync, симплекс / talkaround)
#    * приём TDMA Direct Mode (DCDM, одночастотный репитер SFR, ETSI TS1/TS2 sync)
#    * устойчивая калибровка уровней GFSK-демодулятора (процентили вместо min/max) для пакетных сигналов
#    * тактовая синхронизация по центру глазка с окном 60 символов (станции с неточной символьной частотой)
#    * обнуление шума в паузах без несущей перед RRC-фильтром (детектор настроен на сигнал после канального
#      фильтра OpenWebRX +-6.25 кГц), пустые символы не портят калибровку
#    * кадры без сигнала не выдаются как голос (нет мусорного хвоста после передачи)
#    * для пакетных сигналов: компенсация переходного процесса DcBlock OpenWebRX в начале каждого пакета
#    * тембр голоса после вокодера: срез ниже 300 Гц, подъём +6 дБ выше 1.2 кГц (DigitalVoiceFilter)
#    * WideRrcFilter: согласованный RRC 4800 Бод, alpha 0.2, 161 отвод (старый был рассчитан не на 4800 Бод)
#  Версия 9:
#    * GFSK-демодулятор (4800 Бод): по синхрослову DMR измеряются фаза отсчёта, сдвиг частоты и уровень
#      каждого пакета, символы пакета (и 5 следующих пакетов суперкадра) решаются заново; задержка 28 мс
#    * одночастотный репитер (AnyTone SFR): первые 11-13 символов пакета заменены заполнителем; первый
#      кадр AMBE восстанавливается декодированием со стираниями (Golay C0+C1) и по плавности высоты тона
#    * исправлена неинициализированная калибровка GFSK-демодулятора при старте (ошибка исходного digiham)
#  Новое в версии 10:
#    * без CACH (MS, DCDM, SFR) каждый таймслот ищется в своём окне +-3 символа: SFR отвечает не ровно через
#      30 мс, раньше декодер видел только один из двух сигналов и перескакивал между ними
#    * выбор слота для звука по качеству (доля кадров AMBE без ошибок), SFR получает небольшой приоритет;
#      переключение только если другой слот стабильно лучше
#    * демодулятор: повторное решение продолжается 3 суперкадра, ожидаемые синхрослова принимаются мягче
#    * декодер всегда продвигается при потере синхронизации (исключено зацикливание)
#  Заменяется ТОЛЬКО файл libdigiham.so. Перед заменой делается резервная копия
#  и создаётся скрипт отката restore.sh в каталоге резервной копии.
#
#  Использование:  sudo bash install-dmr-patch.sh
#                  sudo bash install-dmr-patch.sh --build-only   (только собрать, ничего не менять)
#                  sudo bash install-dmr-patch.sh --allow-security-updates
#                       (разрешить apt обновить системные пакеты, но ТОЛЬКО из noble-security,
#                        без удалений и без затрагивания пакетов OpenWebRX)
# =============================================================================
set -euo pipefail

BUILD_ONLY=0
ALLOW_SEC=0
for arg in "$@"; do
    case "$arg" in
        --build-only) BUILD_ONLY=1 ;;
        --allow-security-updates) ALLOW_SEC=1 ;;
        *) echo "Неизвестный параметр: $arg"; exit 1 ;;
    esac
done

if [ $BUILD_ONLY -eq 0 ] && [ "$EUID" -ne 0 ]; then
    echo "Запустите через sudo"; exit 1
fi

# ---------- 1. Проверка установленной версии ----------
if [ -n "${DIGIHAM_TAG:-}" ]; then
    TAG="$DIGIHAM_TAG"
else
    PKGVER=$(dpkg-query -W -f='${Version}' libdigiham0 2>/dev/null) || { echo "Пакет libdigiham0 не установлен"; exit 1; }
    TAG=${PKGVER#*:}; TAG=${TAG%%-*}; TAG=${TAG%%+*}; TAG=${TAG%%~*}
fi
echo "+ Версия digiham: $TAG"

if [ $BUILD_ONLY -eq 0 ]; then
    LIB=$(dpkg -L libdigiham0 | grep -E '/libdigiham\.so\.[0-9]+(\.[0-9]+)*$' | while read f; do [ -L "$f" ] || echo "$f"; done | head -1)
    [ -n "$LIB" ] && [ -f "$LIB" ] || { echo "Не найден файл библиотеки libdigiham"; exit 1; }
    echo "+ Библиотека: $LIB"
    systemctl cat openwebrx >/dev/null 2>&1 || { echo "Служба openwebrx не найдена"; exit 1; }
fi

# ---------- 2. Резервная копия ----------
if [ $BUILD_ONLY -eq 0 ]; then
    BK=/root/digiham-backup-$(date +%Y%m%d-%H%M%S)
    mkdir -p "$BK"
    cp -a "$LIB" "$BK/"
    echo "$LIB" > "$BK/libpath.txt"
    md5sum "$LIB" > "$BK/md5-original.txt"
    dpkg -l > "$BK/dpkg-list.txt"
    tar czf "$BK/config.tgz" /etc/openwebrx /var/lib/openwebrx /etc/codecserver 2>/dev/null || true
    cat > "$BK/restore.sh" <<EOF_RESTORE
#!/bin/bash
# Откат: возвращает исходную libdigiham из этой резервной копии
set -e
[ "\$EUID" -eq 0 ] || { echo "Запустите через sudo"; exit 1; }
systemctl stop openwebrx
install -m 644 "$BK/$(basename "$LIB")" "$LIB"
ldconfig
apt-mark unhold libdigiham0 >/dev/null 2>&1 || true
systemctl start openwebrx
md5sum -c "$BK/md5-original.txt" && echo "Исходная библиотека восстановлена."
EOF_RESTORE
    chmod +x "$BK/restore.sh"
    echo "+ Резервная копия: $BK"
    echo "+ Откат:           sudo bash $BK/restore.sh"
fi

# ---------- 3. Зависимости для сборки ----------
if [ -n "${CSDR_TAG:-}" ]; then
    CSDR="$CSDR_TAG"
else
    CSDR=$(dpkg-query -W -f='${Version}' libcsdr0 2>/dev/null) || { echo "Пакет libcsdr0 не установлен"; exit 1; }
    CSDR=${CSDR#*:}; CSDR=${CSDR%%-*}; CSDR=${CSDR%%+*}; CSDR=${CSDR%%~*}
fi
echo "+ Версия csdr: $CSDR (заголовки будут собраны во временный каталог, в систему не ставятся)"

# libcsdr-dev через apt НЕ ставим: в репозитории другая версия, она обновила бы работающий libcsdr0
DEPS="git cmake build-essential binutils pkg-config libcodecserver-dev libicu-dev libfftw3-dev libsamplerate0-dev"
ADDED=""
if [ $BUILD_ONLY -eq 0 ]; then
    for p in $DEPS; do dpkg-query -W -f='${Status}' "$p" 2>/dev/null | grep -q "install ok installed" || ADDED="$ADDED $p"; done
    if [ -n "$ADDED" ]; then
        apt-get update -qq
        # холостой прогон: разрешаем только установку новых пакетов, без обновления и удаления существующих
        SIM=$(LC_ALL=C apt-get install -s -y --no-install-recommends $ADDED)
        CHANGED=$(echo "$SIM" | grep -E '^(Inst [^ ]+ \[|Remv )' || true)
        if [ -n "$CHANGED" ] && [ $ALLOW_SEC -eq 1 ]; then
            # допускаются только обновления безопасности Ubuntu; удаления и пакеты OpenWebRX — нет
            BAD=$(echo "$CHANGED" | grep -vE '^Inst [^ ]+ \[.*noble-security' || true)
            OWRX=$(echo "$CHANGED" | grep -E '^Inst (openwebrx|python3-csdr|python3-digiham|libcsdr|libdigiham|digiham|codecserver|libcodecserver|csdr)' || true)
            if [ -z "$BAD" ] && [ -z "$OWRX" ]; then
                echo "+ Будут обновлены (только noble-security):"
                echo "$CHANGED" | awk '{print "    " $2 " " $3 " -> " $4}'
                echo "$CHANGED" > "$BK/security-updates.txt"
                CHANGED=""
            else
                echo "!!! Есть изменения вне noble-security или затрагивающие OpenWebRX:"
                echo "$BAD"; echo "$OWRX"
            fi
        fi
        if [ -n "$CHANGED" ]; then
            echo "!!! Для установки зависимостей apt хочет изменить уже установленные пакеты:"
            echo "$CHANGED"
            echo "Ничего не меняю. Пришлите этот вывод."
            echo "(если это только обновления безопасности Ubuntu, можно запустить с --allow-security-updates)"
            exit 1
        fi
        echo "+ Временно устанавливаю:$ADDED"
        if [ $ALLOW_SEC -eq 1 ]; then
            apt-get install -y --no-install-recommends $ADDED
        else
            apt-get install -y --no-install-recommends --no-upgrade $ADDED
        fi
    fi
fi

# ---------- 4. Сборка ----------
WORK=$(mktemp -d /tmp/digiham-dmr.XXXXXX)
trap 'rm -rf "$WORK"' EXIT

echo "+ Сборка csdr $CSDR во временный каталог..."
git clone -q https://github.com/luarvique/csdr.git "$WORK/csdr"
git -C "$WORK/csdr" checkout -q "$CSDR" || { echo "В репозитории csdr нет тега $CSDR"; exit 1; }
mkdir "$WORK/csdr/build"
( cd "$WORK/csdr/build" && cmake .. -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$WORK/prefix" >/dev/null \
  && make -j"$(nproc)" >/dev/null && make install >/dev/null )
CSDR_CFG=$(dirname "$(find "$WORK/prefix" -name 'CsdrConfig.cmake' | head -1)")
[ -d "$CSDR_CFG" ] || { echo "Не удалось собрать csdr"; exit 1; }

echo "+ Сборка digiham $TAG с патчем..."
git clone -q https://github.com/luarvique/digiham.git "$WORK/digiham"
cd "$WORK/digiham"
git checkout -q "$TAG" || { echo "В репозитории нет тега $TAG"; exit 1; }
git apply - <<'EOF_PATCH'
diff --git a/src/digitalvoice_filter/digitalvoice_filter.cpp b/src/digitalvoice_filter/digitalvoice_filter.cpp
index 1b6cc89..118ab58 100644
--- a/src/digitalvoice_filter/digitalvoice_filter.cpp
+++ b/src/digitalvoice_filter/digitalvoice_filter.cpp
@@ -3,43 +3,49 @@
 
 using namespace Digiham::DigitalVoice;
 
+/*
+ * Voice shaping filter for the output of the (software) AMBE / IMBE vocoder, 8 kHz.
+ *
+ * The original 5th order 200 - 3400 Hz band pass left the strong low frequency content produced by the vocoder
+ * (measured: 38 percent of the energy below 300 Hz vs. 1 percent for the same speaker received in analog FM), which
+ * made the voice sound dull and "low". This cascade of biquads gives a spectral balance close to the analog reference:
+ *   - 4th order Butterworth high pass at 300 Hz
+ *   - high shelf +6 dB from 1.2 kHz (RBJ, S = 1)
+ *   - 2nd order Butterworth low pass at 3.4 kHz
+ * The filter state is kept in the existing xv member (class layout unchanged). The output is attenuated by 6 dB and
+ * clipped to avoid overflow; the AGC that follows in OpenWebRX restores the level.
+ */
+namespace {
+    // b0, b1, b2, a1, a2 (a0 = 1)
+    const float SECTIONS[4][5] = {
+        { 7.344079979886e-01, -1.468815995977e+00, 7.344079979886e-01, -1.599719671050e+00, 6.451760153131e-01 },
+        { 1.000000000000e+00, -2.000000000000e+00, 1.000000000000e+00, -1.785253057254e+00, 8.359813686170e-01 },
+        { 1.606606618197e+00, -1.465094430904e+00, 5.183111758123e-01, -5.697224662936e-01, 2.295458293990e-01 },
+        { 7.157374098681e-01, 1.431474819736e+00, 7.157374098681e-01, 1.348967745253e+00, 5.139818942197e-01 }
+    };
+    const int NUM_SECTIONS = 4;
+    const float OUTPUT_GAIN = 0.5f;
+}
+
 void DigitalVoiceFilter::process(short *input, short *output, size_t length) {
     for (size_t i = 0; i < length; i++) {
-        output[i] = (short) (filter((float)input[i] / SHRT_MAX) * SHRT_MAX);
+        float v = filter((float)input[i] / SHRT_MAX) * SHRT_MAX;
+        if (v > SHRT_MAX) v = SHRT_MAX;
+        if (v < -SHRT_MAX) v = -SHRT_MAX;
+        output[i] = (short) v;
     }
 }
 
-/*
-filter parameter:
-
-filtertype	=	Butterworth
-passtype	=	Bandpass
-ripple	=
-order	=	5
-samplerate	=	8000
-corner1	=	200
-corner2	=	3400
-adzero	=
-logmin	=
-*/
-
-/* Digital filter designed by mkfilter/mkshape/gencode   A.J. Fisher
-   Command line: /www/usr/fisher/helpers/mkfilter -Bu -Bp -o 5 -a 2.5000000000e-02 4.2500000000e-01 -l */
-
-// this is what mkfilter gives us, but i have experienced clipping based on this
-//#define GAIN   2.823549227e+00
-// this seems to work, but is purely based on experimentation
-# define GAIN 5
-
 float DigitalVoiceFilter::filter(float sample) {
-    xv[0] = xv[1]; xv[1] = xv[2]; xv[2] = xv[3]; xv[3] = xv[4]; xv[4] = xv[5]; xv[5] = xv[6]; xv[6] = xv[7]; xv[7] = xv[8]; xv[8] = xv[9]; xv[9] = xv[10];
-    xv[10] = sample / GAIN;
-    yv[0] = yv[1]; yv[1] = yv[2]; yv[2] = yv[3]; yv[3] = yv[4]; yv[4] = yv[5]; yv[5] = yv[6]; yv[6] = yv[7]; yv[7] = yv[8]; yv[8] = yv[9]; yv[9] = yv[10];
-    yv[10] =   (xv[10] - xv[0]) + 5 * (xv[2] - xv[8]) + 10 * (xv[6] - xv[4])
-               + (  0.1254306222 * yv[0]) + (  0.1285714097 * yv[1])
-               + ( -0.8106454980 * yv[2]) + ( -0.7664515771 * yv[3])
-               + (  2.1846187758 * yv[4]) + (  1.8106678608 * yv[5])
-               + ( -3.1465011600 * yv[6]) + ( -2.0391991609 * yv[7])
-               + (  2.4873968618 * yv[8]) + (  1.0249072542 * yv[9]);
-    return yv[10];
-}
\ No newline at end of file
+    // transposed direct form II, two state values per section, stored in xv[]
+    float x = sample;
+    for (int s = 0; s < NUM_SECTIONS; s++) {
+        const float* c = SECTIONS[s];
+        float* z = &xv[2 * s];
+        float y = c[0] * x + z[0];
+        z[0] = c[1] * x - c[3] * y + z[1];
+        z[1] = c[2] * x - c[4] * y;
+        x = y;
+    }
+    return x * OUTPUT_GAIN;
+}
diff --git a/src/dmr_decoder/dmr_phase.cpp b/src/dmr_decoder/dmr_phase.cpp
index b82ec22..1fd98cf 100644
--- a/src/dmr_decoder/dmr_phase.cpp
+++ b/src/dmr_decoder/dmr_phase.cpp
@@ -1,10 +1,12 @@
 #include <cstring>
+#include <algorithm>
 #include "dmr_phase.hpp"
 #include "dmr_meta.hpp"
 #include "emb.hpp"
 #include "cach.hpp"
 #include "slottype.hpp"
 #include "gps.hpp"
+#include "sfr_repair.hpp"
 
 extern "C" {
 #include "hamming_distance.h"
@@ -15,21 +17,37 @@ extern "C" {
 
 using namespace Digiham::Dmr;
 
-int Phase::getSyncType(unsigned char *potentialSync) {
-    if (hamming_distance((uint8_t*) potentialSync, (uint8_t*) dmr_bs_data_sync, SYNC_SIZE) <= 3) {
-        return SYNCTYPE_DATA;
-    }
-    if (hamming_distance((uint8_t*) potentialSync, (uint8_t*) dmr_bs_voice_sync, SYNC_SIZE) <= 3) {
-        return SYNCTYPE_VOICE;
-    }
-    if (hamming_distance((uint8_t*) potentialSync, (uint8_t*) dmr_ms_data_sync, SYNC_SIZE) <= 3) {
-        return SYNCTYPE_DATA;
-    }
-    if (hamming_distance((uint8_t*) potentialSync, (uint8_t*) dmr_ms_voice_sync, SYNC_SIZE) <= 3) {
-        return SYNCTYPE_VOICE;
+SyncInfo Phase::getSyncInfo(unsigned char *potentialSync) {
+    struct Pattern {
+        const unsigned char* sync;
+        int type;
+        int source;
+        int slot;
+    };
+    const Pattern patterns[] = {
+        { dmr_bs_data_sync,      SYNCTYPE_DATA,  SYNCSOURCE_BS,     -1 },
+        { dmr_bs_voice_sync,     SYNCTYPE_VOICE, SYNCSOURCE_BS,     -1 },
+        { dmr_ms_data_sync,      SYNCTYPE_DATA,  SYNCSOURCE_MS,     -1 },
+        { dmr_ms_voice_sync,     SYNCTYPE_VOICE, SYNCSOURCE_MS,     -1 },
+        { dmr_dm_ts1_data_sync,  SYNCTYPE_DATA,  SYNCSOURCE_DIRECT,  0 },
+        { dmr_dm_ts1_voice_sync, SYNCTYPE_VOICE, SYNCSOURCE_DIRECT,  0 },
+        { dmr_dm_ts2_data_sync,  SYNCTYPE_DATA,  SYNCSOURCE_DIRECT,  1 },
+        { dmr_dm_ts2_voice_sync, SYNCTYPE_VOICE, SYNCSOURCE_DIRECT,  1 },
+    };
+    SyncInfo info;
+    for (const auto& p: patterns) {
+        if (hamming_distance((uint8_t*) potentialSync, (uint8_t*) p.sync, SYNC_SIZE) <= 3) {
+            info.type = p.type;
+            info.source = p.source;
+            info.slot = p.slot;
+            break;
+        }
     }
+    return info;
+}
 
-    return -1;
+int Phase::getSyncType(unsigned char *potentialSync) {
+    return getSyncInfo(potentialSync).type;
 }
 
 int SyncPhase::getRequiredData() {
@@ -59,47 +77,109 @@ FramePhase::~FramePhase() {
 }
 
 int FramePhase::getRequiredData() {
-    return FRAME_SIZE;
+    return FRAME_SIZE + FRAME_ALIGN_WINDOW;
 }
 
 Digiham::Phase *FramePhase::process(Csdr::Reader<unsigned char> *data, Csdr::Writer<unsigned char> *output) {
-    Cach* cach = Cach::parse(data->getReadPointer());
+    // Without CACH (MS / direct mode / single frequency repeater) the two timeslots come from different transmitters
+    // and are not exactly 30 ms apart (an SFR answers ~1.3 symbols late). Every frame is therefore read from a window
+    // of FRAME_ALIGN_WINDOW symbols: the sync is searched around the position learned for this slot, and the
+    // embedded-signalling frames of the slot use that position as well. Repeater (BS) signals keep the fixed grid.
+    int align = 0;
+    if (!bsMode) {
+        int predicted = slot < 0 ? 0 : (slot ^ 1);
+        // expected start of this slot's frame: one TDMA cycle (288 symbols) after its previous frame
+        int expected = FRAME_ALIGN_WINDOW / 2;
+        if (slotStart[predicted] >= 0) {
+            int64_t e = slotStart[predicted] + 2 * FRAME_SIZE - readPos;
+            if (e >= 0 && e <= FRAME_ALIGN_WINDOW) expected = (int) e;
+        }
+        align = expected;
+        for (int k = 0; k <= FRAME_ALIGN_WINDOW; k++) {
+            int d = expected + ((k & 1) ? (k + 1) / 2 : -(k / 2));
+            if (d < 0 || d > FRAME_ALIGN_WINDOW) continue;
+            if (getSyncInfo(data->getReadPointer() + d + syncOffset).type > 0) {
+                align = d;
+                break;
+            }
+        }
+    }
+    unsigned char* base = data->getReadPointer() + align;
+    SyncInfo sync = getSyncInfo(base + syncOffset);
+
+    // the sync pattern tells us where the signal comes from. only repeater (BS) transmissions carry a CACH;
+    // for MS (simplex) and direct mode (DCDM / single frequency repeater) the CACH position is guard time / noise,
+    // and since hamming(7,4) "corrects" any 7 bits, parsing it would yield random slot numbers.
+    if (sync.type > 0) {
+        bool newBsMode = sync.source == SYNCSOURCE_BS;
+        if (newBsMode != bsMode) {
+            bsMode = newBsMode;
+            slotStability = 0;
+        }
+    }
+
     // slots should always be alternating, but may be overridden by 100% correct tact
     // this is our assumption of what the next slot should be, based on the last slot:
     unsigned char next = slot ^ 1;
-    if (cach->hasTact()) {
-        // is our assumption correct?
-        if (cach->getTact()->getSlot() != next) {
-            // no. act according to the level of confidence aka. slotStability
-            if (slotStability < 5) {
-                slotStability = 0;
-                slot = cach->getTact()->getSlot();
-                // if we do switch, reset the other slot
-                unsigned char otherSlot = slot ^ 1;
-                syncTypes[otherSlot] = -1;
-                ((MetaCollector*) meta)->withSlot(otherSlot, [] (Slot* s) { s->reset(); });
-                if (activeSlot == otherSlot) activeSlot = -1;
-            } else {
-                // no need to check for a lower boundary since once the stability goes below the threshold, the other
-                // branch of this if kicks in
-                slotStability--;
-                if (slot != -1) {
-                    slot = next;
+
+    if (!bsMode) {
+        if (sync.slot >= 0) {
+            // direct mode: the sync pattern itself identifies the timeslot
+            slot = sync.slot;
+        } else if (slot == -1) {
+            // MS sourced transmission: there is no slot information on air, use a pseudo-slot
+            slot = 0;
+        } else {
+            slot = next;
+        }
+    } else {
+        Cach* cach = Cach::parse(base);
+        if (cach->hasTact()) {
+            // is our assumption correct?
+            if (cach->getTact()->getSlot() != next) {
+                // no. act according to the level of confidence aka. slotStability
+                if (slotStability < 5) {
+                    slotStability = 0;
+                    slot = cach->getTact()->getSlot();
+                    // if we do switch, reset the other slot
+                    unsigned char otherSlot = slot ^ 1;
+                    syncTypes[otherSlot] = -1;
+                    ((MetaCollector*) meta)->withSlot(otherSlot, [] (Slot* s) { s->reset(); });
+                    if (activeSlot == otherSlot) activeSlot = -1;
+                } else {
+                    // no need to check for a lower boundary since once the stability goes below the threshold, the other
+                    // branch of this if kicks in
+                    slotStability--;
+                    if (slot != -1) {
+                        slot = next;
+                    }
                 }
+            } else {
+                if (++slotStability > 100) slotStability = 100;
+                slot = next;
             }
-        } else {
-            if (++slotStability > 100) slotStability = 100;
+        } else if (slot != -1) {
+            if (slotStability-- < -100) slotStability = -100;
             slot = next;
         }
-    } else if (slot != -1) {
-        if (slotStability-- < -100) slotStability = -100;
-        slot = next;
+
+        delete cach;
     }
 
-    delete cach;
+    // A frame consisting (almost) only of one symbol value carries no signal: this is what the demodulator produces
+    // for blanked carrier-off gaps. Such frames must neither be output as voice nor keep the sync alive (an all-zero
+    // EMB happens to be a valid codeword).
+    bool dead = false;
+    {
+        unsigned int histogram[4] = { 0, 0, 0, 0 };
+        unsigned char* raw = base;
+        for (int i = 0; i < FRAME_SIZE; i++) histogram[raw[i] & 3]++;
+        unsigned int most = std::max(std::max(histogram[0], histogram[1]), std::max(histogram[2], histogram[3]));
+        dead = most > FRAME_SIZE * 3 / 4;
+    }
 
     if (slot != -1) {
-        int syncType = getSyncType(data->getReadPointer() + syncOffset);
+        int syncType = dead ? -1 : sync.type;
         if (syncType > 0) {
             // increase sync count, cap at 5
             if (++syncCount > 5) syncCount = 5;
@@ -114,7 +194,7 @@ Digiham::Phase *FramePhase::process(Csdr::Reader<unsigned char> *data, Csdr::Wri
             });
             superframeCounter[slot] = 0;
             embCollectors[slot]->reset();
-        } else if (syncTypes[slot] == SYNCTYPE_VOICE && superframeCounter[slot] < 5) {
+        } else if (!dead && syncTypes[slot] == SYNCTYPE_VOICE && superframeCounter[slot] < 5) {
             // voice mode has superframes consisting of 6 normal frames
             // the first frame is expected to have a normal sync (covered above)
             // the remaining five contain embedded data
@@ -125,7 +205,7 @@ Digiham::Phase *FramePhase::process(Csdr::Reader<unsigned char> *data, Csdr::Wri
             // try to decode as embedded signalling
             for (int i = 0; i < 2; i++) {
                 unsigned int offset = syncOffset + i * 20;
-                unsigned char* raw = data->getReadPointer() + offset;
+                unsigned char* raw = base + offset;
                 for (int k = 0; k < 4; k++) {
                     emb_data = (emb_data << 2) | raw[k];
                 }
@@ -139,7 +219,7 @@ Digiham::Phase *FramePhase::process(Csdr::Reader<unsigned char> *data, Csdr::Wri
 
                 // parse actual embedded data
                 unsigned char embedded_data[4] = {0};
-                unsigned char* emb_raw = data->getReadPointer() + syncOffset + 4;
+                unsigned char* emb_raw = base + syncOffset + 4;
                 for (int i = 0; i < 16; i++) {
                     embedded_data[i / 4] |= emb_raw[i] << (6 - (i % 4) * 2);
                 }
@@ -180,8 +260,10 @@ Digiham::Phase *FramePhase::process(Csdr::Reader<unsigned char> *data, Csdr::Wri
                     });
                     if (activeSlot == slot) activeSlot = -1;
                 }
-                if (--syncCount < 0) {
+                if (!otherSlotAlive() && --syncCount < 0) {
                     ((MetaCollector*) meta)->reset();
+                    // always make progress (the sync search could otherwise find the same position again)
+                    data->advance(1);
                     return new SyncPhase();
                 }
             }
@@ -198,30 +280,74 @@ Digiham::Phase *FramePhase::process(Csdr::Reader<unsigned char> *data, Csdr::Wri
                 });
                 if (activeSlot == slot) activeSlot = -1;
             }
-            if (--syncCount < 0) {
+            if (!otherSlotAlive() && --syncCount < 0) {
                 ((MetaCollector*) meta)->reset();
+                // always make progress (the sync search could otherwise find the same position again)
+                data->advance(1);
                 return new SyncPhase();
             }
         }
 
-        if (syncTypes[slot] == SYNCTYPE_VOICE) {
+        if (syncTypes[slot] == SYNCTYPE_VOICE && !dead) {
+            unsigned char sym[108];
+            unsigned char* payloadRaw = base + CACH_SIZE;
+            for (int i = 0; i < 54; i++) sym[i] = payloadRaw[i] & 3;
+            payloadRaw += 54 + SYNC_SIZE;
+            for (int i = 0; i < 54; i++) sym[54 + i] = payloadRaw[i] & 3;
+
+            unsigned char dl2[72], dl3[72];
+            SfrRepair::deinterleave(sym + 36, dl2);
+            SfrRepair::deinterleave(sym + 72, dl3);
+            int b0next = -1, b0last = -1;
+            bool clean2 = SfrRepair::cleanFrame(dl2, b0next);
+            bool clean3 = SfrRepair::cleanFrame(dl3, b0last);
+            bool filler = SfrRepair::isFiller(sym);
+
+            // quality of this slot: share of error free AMBE frames (frames 2 and 3; frame 1 may be SFR filler)
+            float q = ((clean2 ? 1.0f : 0.0f) + (clean3 ? 1.0f : 0.0f)) / 2.0f;
+            slotQuality[slot] = slotQuality[slot] < 0 ? q : slotQuality[slot] * 0.85f + q * 0.15f;
+            slotSfr[slot] = filler ? 8 : std::max(0, slotSfr[slot] - 1);
+
+            // both slots carry voice (e.g. an operator and the single frequency repeater relaying him):
+            // switch to this slot only if it is clearly and consistently better than the one being played.
+            // A single frequency repeater gets a small bonus: it is the copy everybody else hears.
+            if (((slot + 1) & slotFilter) && activeSlot != -1 && activeSlot != slot) {
+                int other = activeSlot;
+                if (syncTypes[other] == SYNCTYPE_VOICE && ((other + 1) & slotFilter) && slotQuality[other] >= 0) {
+                    float mine = slotQuality[slot] + (slotSfr[slot] > 0 ? 0.1f : 0.0f);
+                    float theirs = slotQuality[other] + (slotSfr[other] > 0 ? 0.1f : 0.0f);
+                    if (mine > theirs + 0.2f) {
+                        if (++switchVotes >= 3) {
+                            activeSlot = slot;
+                            switchVotes = 0;
+                        }
+                    } else {
+                        switchVotes = 0;
+                    }
+                } else {
+                    activeSlot = -1;
+                    switchVotes = 0;
+                }
+            }
+
             // don't output anything if the slot is muted
             // don't output anything if the other slot is active
             if (((slot + 1) & slotFilter) && (activeSlot == -1 || activeSlot == slot)) {
                 activeSlot = slot;
-                // extract payload data
                 unsigned char* payload = output->getWritePointer();
                 std::memset(payload, 0, 27);
-                // first half
-                unsigned char* payloadRaw = data->getReadPointer() + CACH_SIZE;
-                for (int i = 0; i < 54; i++) {
-                    payload[i / 4] |= (payloadRaw[i] & 3) << (6 - 2 * (i % 4));
+
+                // single frequency repeater: first symbols of the burst are a +-1 filler -> repair AMBE frame 1
+                if (filler) {
+                    int refs[2]; int nrefs = 0;
+                    if (clean2 && b0next < 120) refs[nrefs++] = b0next;
+                    if (sfrPrevB0[slot] >= 0 && sfrPrevB0[slot] < 120) refs[nrefs++] = sfrPrevB0[slot];
+                    SfrRepair::repair(sym, clean2 ? dl2 : nullptr, refs, nrefs);
                 }
+                sfrPrevB0[slot] = clean3 ? b0last : -1;
 
-                // second half
-                payloadRaw += 54 + SYNC_SIZE;
-                for (int i = 0; i < 54; i++) {
-                    payload[(i + 54) / 4] |= (payloadRaw[i] & 3) << (6 - 2 * ((i + 54) % 4));
+                for (int i = 0; i < 108; i++) {
+                    payload[i / 4] |= sym[i] << (6 - 2 * (i % 4));
                 }
                 output->advance(27);
             }
@@ -229,17 +355,20 @@ Digiham::Phase *FramePhase::process(Csdr::Reader<unsigned char> *data, Csdr::Wri
             if (activeSlot == slot) {
                 activeSlot = -1;
             }
+            sfrPrevB0[slot] = -1;
+            slotQuality[slot] = -1.0f;
+            slotSfr[slot] = 0;
 
             talkerAliasCollector[slot]->reset();
 
             if (syncTypes[slot] == SYNCTYPE_DATA) {
                 uint32_t slot_type = 0;
-                unsigned char* slot_type_raw = data->getReadPointer() + syncOffset - 5;
+                unsigned char* slot_type_raw = base + syncOffset - 5;
                 for (int i = 0; i < 5; i++) {
                     slot_type = (slot_type << 2) | (slot_type_raw[i] & 3);
                 }
 
-                slot_type_raw = data->getReadPointer() + syncOffset + SYNC_SIZE;
+                slot_type_raw = base + syncOffset + SYNC_SIZE;
                 for (int i = 0; i < 5; i++) {
                     slot_type = (slot_type << 2) | (slot_type_raw[i] & 3);
                 }
@@ -255,7 +384,7 @@ Digiham::Phase *FramePhase::process(Csdr::Reader<unsigned char> *data, Csdr::Wri
                         // extract payload data
                         uint8_t payload[25] = { 0 };
                         // first half
-                        unsigned char* payloadRaw = data->getReadPointer() + CACH_SIZE;
+                        unsigned char* payloadRaw = base + CACH_SIZE;
                         // 54 - 5 = 49 // compensate for the slot type PDU
                         for (int k = 0; k < 49; k++) {
                             payload[k / 4] |= (payloadRaw[k] & 3) << (6 - 2 * (k % 4));
@@ -297,7 +426,17 @@ Digiham::Phase *FramePhase::process(Csdr::Reader<unsigned char> *data, Csdr::Wri
         }
     }
 
-    data->advance(FRAME_SIZE);
+    if (!bsMode && slot >= 0) {
+        // remember where this slot's frame started; read the next frame (other slot) from FRAME_ALIGN_WINDOW / 2 earlier
+        slotStart[slot] = readPos + align;
+        slotStart[slot ^ 1] = slotStart[slot ^ 1] >= 0 && readPos + align - slotStart[slot ^ 1] < 4 * FRAME_SIZE ? slotStart[slot ^ 1] : -1;
+        int step = FRAME_SIZE + align - FRAME_ALIGN_WINDOW / 2;
+        data->advance(step);
+        readPos += step;
+    } else {
+        data->advance(FRAME_SIZE);
+        readPos += FRAME_SIZE;
+    }
     return this;
 }
 
@@ -338,6 +477,14 @@ void FramePhase::handleLc(Lc *lc) {
     }
 }
 
+bool FramePhase::otherSlotAlive() {
+    // in a repeater signal both slots are always transmitted, so a missing sync is a real loss of signal.
+    // MS / direct mode transmissions may only occupy a single timeslot; the empty one must not tear down the sync
+    // as long as the other slot is still receiving valid frames.
+    if (bsMode || slot < 0) return false;
+    return slotSyncCount[slot ^ 1] > 0;
+}
+
 void FramePhase::setSlotFilter(unsigned char filter) {
     slotFilter = filter;
     // if the new filter mutes the active slot -> reset active slot
diff --git a/src/dmr_decoder/dmr_phase.hpp b/src/dmr_decoder/dmr_phase.hpp
index 23e139c..65a0a17 100644
--- a/src/dmr_decoder/dmr_phase.hpp
+++ b/src/dmr_decoder/dmr_phase.hpp
@@ -1,5 +1,7 @@
 #pragma once
 
+#include <cstdint>
+
 #include "phase.hpp"
 #include "embedded.hpp"
 #include "talkeralias.hpp"
@@ -9,6 +11,8 @@
 
 // full frame including CACH, SYNC and the two payload blocks
 #define FRAME_SIZE 144
+// search window (symbols) for the sync of each slot in transmissions without CACH
+#define FRAME_ALIGN_WINDOW 6
 
 #define SYNCTYPE_DATA 1
 #define SYNCTYPE_VOICE 2
@@ -16,11 +20,29 @@
 #define META_TYPE_DIRECT 1
 #define META_TYPE_GROUP 2
 
+// origin of a detected sync pattern
+#define SYNCSOURCE_BS 1      // repeater / base station: CACH + TACT present
+#define SYNCSOURCE_MS 2      // mobile station (simplex, repeater uplink): no CACH, slot unknown
+#define SYNCSOURCE_DIRECT 3  // TDMA direct mode (DCDM, single frequency repeater): no CACH, slot from sync
+
 namespace Digiham::Dmr {
 
+    struct SyncInfo {
+        int type = -1;    // SYNCTYPE_DATA / SYNCTYPE_VOICE, -1 = none
+        int source = -1;  // SYNCSOURCE_*
+        int slot = -1;    // 0 / 1 for direct mode, -1 otherwise
+    };
+
     class Phase: public Digiham::Phase {
         protected:
             int getSyncType(unsigned char* potentialSync);
+            SyncInfo getSyncInfo(unsigned char* potentialSync);
+
+            // ETSI TS 102 361-1 table 9.2: TDMA direct mode sync patterns
+            const unsigned char dmr_dm_ts1_voice_sync[SYNC_SIZE] = { 1,1,3,1,1,1,1,3,1,3,3,3,1,3,1,3,1,1,1,3,3,3,3,3 };
+            const unsigned char dmr_dm_ts1_data_sync[SYNC_SIZE] =  { 3,3,1,3,3,3,3,1,3,1,1,1,3,1,3,1,3,3,3,1,1,1,1,1 };
+            const unsigned char dmr_dm_ts2_voice_sync[SYNC_SIZE] = { 1,3,3,1,3,3,3,3,3,1,1,1,3,3,1,1,1,1,3,1,1,1,3,3 };
+            const unsigned char dmr_dm_ts2_data_sync[SYNC_SIZE] =  { 3,1,1,3,1,1,1,1,1,3,3,3,1,1,3,3,3,3,1,3,3,3,1,1 };
 
             const unsigned char dmr_bs_data_sync[SYNC_SIZE] =  { 3,1,3,3,3,3,1,1,1,3,3,1,1,3,1,1,3,1,3,3,1,1,3,1 };
             const unsigned char dmr_bs_voice_sync[SYNC_SIZE] = { 1,3,1,1,1,1,3,3,3,1,1,3,3,1,3,3,1,3,1,1,3,3,1,3 };
@@ -48,6 +70,7 @@ namespace Digiham::Dmr {
             void setSlotFilter(unsigned char filter);
         private:
             void handleLc(Lc* lc);
+            bool otherSlotAlive();
             int syncCount = 0;
             int slot = -1;
             int slotStability = 0;
@@ -56,8 +79,21 @@ namespace Digiham::Dmr {
             EmbeddedCollector* embCollectors[2];
             TalkerAliasCollector* talkerAliasCollector[2];
             int activeSlot = -1;
+            // true while the signal comes from a repeater (CACH/TACT is meaningful)
+            // false for MS / direct mode transmissions, where the CACH position holds no valid data
+            bool bsMode = true;
             unsigned char slotFilter = 3;
             unsigned char superframeCounter[2] = {0, 0};
+            // pitch (b0) of the last AMBE frame output per slot, -1 = unknown (SFR first frame repair)
+            int sfrPrevB0[2] = {-1, -1};
+            // voice slot selection: share of error free AMBE frames per slot (moving average, -1 = none yet),
+            // bursts left in which a slot still counts as single frequency repeater, consecutive "better" votes
+            float slotQuality[2] = {-1.0f, -1.0f};
+            int slotSfr[2] = {0, 0};
+            int switchVotes = 0;
+            // per slot position of the frame inside the read window (see FRAME_ALIGN_WINDOW)
+            int64_t slotStart[2] = {-1, -1};   // symbol position of the last frame of each slot
+            int64_t readPos = 0;               // symbols consumed by this phase
     };
 
 }
\ No newline at end of file
diff --git a/src/dmr_decoder/sfr_repair.hpp b/src/dmr_decoder/sfr_repair.hpp
new file mode 100644
index 0000000..4d9c887
--- /dev/null
+++ b/src/dmr_decoder/sfr_repair.hpp
@@ -0,0 +1,117 @@
+#pragma once
+// Repair of the first AMBE frame of voice bursts sent by single frequency repeaters (AnyTone SFR):
+// the repeater replaces the first 11..13 symbols of every burst with a +-1 filler while its transmitter settles.
+// Those symbols carry 6 of the 12 C0 data bits (pitch MSBs) and C0/C1 parity. The frame is recovered by
+// erasure decoding of C0 jointly with C1 (C1 scrambling depends on C0 data), ties resolved by pitch continuity.
+#include <cstdint>
+#include <cstdlib>
+#include <cmath>
+
+namespace Digiham::Dmr::SfrRepair {
+
+    static const int PERM[72] = {
+        21,17,13,9,5,1,68,64,60,56,52,48,44,40,36,32,28,24,20,16,12,8,4,0,
+        42,38,34,30,26,22,18,14,10,6,2,69,65,61,57,53,49,45,41,37,33,29,25,15,
+        11,7,3,70,66,62,58,54,50,46,71,67,63,59,55,51,47,43,39,35,31,27,23,19 };
+
+    struct Tables {
+        uint32_t cw23[4096]; uint32_t cw24[4096]; uint32_t pn[4096];
+        Tables() {
+            for (uint32_t d = 0; d < 4096; d++) {
+                uint32_t a = d << 11;
+                for (int i = 22; i >= 11; i--) if (a >> i & 1) a ^= 0xC75u << (i - 11);
+                uint32_t c = (d << 11) | a;
+                cw23[d] = c;
+                cw24[d] = (c << 1) | (__builtin_popcount(c) & 1);
+                uint32_t pr = 16 * d, m = 0;
+                for (int i = 1; i < 24; i++) {
+                    pr = (173 * pr + 13849) % 65536;
+                    // pr[i] -> fr1[23 - i]
+                    if (pr / 32768) m |= 1u << (23 - i);
+                }
+                pn[d] = m;
+            }
+        }
+    };
+    static const Tables& tables() { static Tables t; return t; }
+
+    // frame bits: dl[72] deinterleaved; returns integers for C0 (24), C1 (23)
+    static void split(const unsigned char* dl, uint32_t& f0, uint32_t& f1) {
+        f0 = 0; f1 = 0;
+        for (int j = 0; j < 24; j++) f0 |= (uint32_t) dl[j] << j;
+        for (int j = 0; j < 23; j++) f1 |= (uint32_t) dl[24 + j] << j;
+    }
+    static void deinterleave(const unsigned char* sym36, unsigned char* dl) {
+        unsigned char il[72];
+        for (int k = 0; k < 36; k++) { il[2 * k] = (sym36[k] >> 1) & 1; il[2 * k + 1] = sym36[k] & 1; }
+        for (int i = 0; i < 72; i++) dl[i] = il[PERM[i]];
+    }
+    static void interleave(const unsigned char* dl, unsigned char* sym36) {
+        unsigned char il[72];
+        for (int i = 0; i < 72; i++) il[PERM[i]] = dl[i];
+        for (int k = 0; k < 36; k++) sym36[k] = (il[2 * k] << 1) | il[2 * k + 1];
+    }
+    // hard ML decode; returns true if frame is error free, b0 = pitch index
+    static bool cleanFrame(const unsigned char* dl, int& b0) {
+        const Tables& t = tables();
+        uint32_t f0, f1; split(dl, f0, f1);
+        int i0 = -1;
+        for (int d = 0; d < 4096; d++) if (t.cw24[d] == f0) { i0 = d; break; }
+        if (i0 < 0) return false;
+        uint32_t f1d = f1 ^ t.pn[i0];
+        bool ok = false;
+        for (int d = 0; d < 4096; d++) if (t.cw23[d] == f1d) { ok = true; break; }
+        if (!ok) return false;
+        b0 = ((i0 >> 8) << 3) | (dl[58 + 11] << 2) | (dl[58 + 10] << 1) | dl[58 + 9];
+        return true;
+    }
+    static bool isFiller(const unsigned char* sym) {
+        int ones = 0;
+        for (int k = 0; k < 11; k++) ones += sym[k] & 1;
+        return ones <= 1;
+    }
+    // sym36: first 36 payload symbols (modified in place). next = deinterleaved frame 2 (same burst) or null,
+    // refs: pitch references (b0) from neighbouring clean frames. returns 1 repaired, 0 = could not repair (frame marked bad)
+    static int repair(unsigned char* sym36, const unsigned char* nextDl, const int* refs, int nrefs) {
+        const Tables& t = tables();
+        unsigned char dl[72]; deinterleave(sym36, dl);
+        uint32_t f0, f1; split(dl, f0, f1);
+        unsigned char d0[4096];
+        for (int ns = 12; ns <= 14; ns++) {
+            bool er[72];
+            for (int p = 0; p < 72; p++) er[p] = PERM[p] < 2 * ns;
+            uint32_t m0 = 0, m1 = 0;
+            for (int j = 0; j < 24; j++) if (!er[j]) m0 |= 1u << j;
+            for (int j = 0; j < 23; j++) if (!er[24 + j]) m1 |= 1u << j;
+            int dmin = 99;
+            for (int d = 0; d < 4096; d++) { d0[d] = __builtin_popcount((t.cw24[d] ^ f0) & m0); if (d0[d] < dmin) dmin = d0[d]; }
+            if (dmin > 0) continue;
+            int l3 = (dl[58 + 11] << 2) | (dl[58 + 10] << 1) | dl[58 + 9];
+            float ref = 0; for (int r = 0; r < nrefs; r++) ref += refs[r]; if (nrefs) ref /= nrefs;
+            int best0 = -1, best1 = -1; float bestCost = 1e9;
+            for (int d = 0; d < 4096; d++) {
+                if (d0[d] != 0) continue;
+                uint32_t x = f1 ^ t.pn[d];
+                int e1 = -1;
+                for (int c = 0; c < 4096; c++) if (__builtin_popcount((t.cw23[c] ^ x) & m1) == 0) { e1 = c; break; }
+                if (e1 < 0) continue;
+                float cost = 0;
+                if (nrefs) cost = std::fmin(std::fabs((float) (((d >> 8) << 3) | l3) - ref) / 4.0f, 4.0f);
+                if (cost < bestCost) { bestCost = cost; best0 = d; best1 = e1; }
+            }
+            if (best0 < 0) continue;
+            uint32_t c0 = t.cw24[best0], c1 = t.cw23[best1] ^ t.pn[best0];
+            for (int j = 0; j < 24; j++) dl[j] = c0 >> j & 1;
+            for (int j = 0; j < 23; j++) dl[24 + j] = c1 >> j & 1;
+            for (int p = 47; p < 72; p++) if (er[p]) dl[p] = nextDl ? nextDl[p] : 0;
+            interleave(dl, sym36);
+            return 1;
+        }
+        // unrecoverable: emit a frame mbelib will conceal (3 C0 data errors + 1 C1 data error -> repeat)
+        uint32_t c0 = t.cw24[0] ^ (7u << 13), c1 = (t.cw23[0] ^ (1u << 15)) ^ t.pn[0];
+        for (int j = 0; j < 24; j++) dl[j] = c0 >> j & 1;
+        for (int j = 0; j < 23; j++) dl[24 + j] = c1 >> j & 1;
+        interleave(dl, sym36);
+        return 0;
+    }
+}
diff --git a/src/gfsk_demodulator/gfsk_demodulator.cpp b/src/gfsk_demodulator/gfsk_demodulator.cpp
index c884c3a..1d10ab4 100644
--- a/src/gfsk_demodulator/gfsk_demodulator.cpp
+++ b/src/gfsk_demodulator/gfsk_demodulator.cpp
@@ -1,15 +1,308 @@
 #include <cfloat>
+#include <algorithm>
+#include <cmath>
+#include <cstdlib>
+#include <cstdint>
+#include <new>
 #include "gfsk_demodulator.hpp"
 
 using namespace Digiham::Fsk;
 
+// Number of symbols used for one timing estimation. Shorter than the original 100 symbols so that the symbol clock can
+// follow transmitters with a less accurate symbol rate (measured: -20 ppm on a cheap DMR handheld), especially when
+// the signal is bursty (one TDMA slot only) and half of every window is carrier-off noise.
+#define TIMING_SYMBOLS 60
+
+/*
+ * Symbols that carry (almost) no signal - e.g. carrier-off gaps of a mobile station that have been blanked by the RRC
+ * filter - are excluded from level calibration and timing recovery, so that the calibration found at the end of one
+ * burst is still valid at the beginning of the next one. A symbol counts as empty if its RMS is below EMPTY_RATIO times
+ * the current outer level (inner symbols are at ~1/3 of the outer level).
+ * The per-symbol flags live behind the variance ring buffer to keep the class layout unchanged.
+ */
+#define EMPTY_RATIO 0.15f
+// safety net: after this many consecutive "empty" symbols (~62 ms, longer than any gap between bursts) symbols are
+// accepted again, so that a calibration that is too high (e.g. after a strong interferer) cannot lock up the demodulator
+#define EMPTY_MAX_RUN 300
+
+namespace {
+    size_t flagsOffset(size_t variance_rb_size) {
+        return sizeof(float) * variance_rb_size;
+    }
+    bool* acceptedFlags(float* variance_rb, size_t variance_rb_size) {
+        return reinterpret_cast<bool*>(reinterpret_cast<char*>(variance_rb) + flagsOffset(variance_rb_size));
+    }
+    unsigned int* emptyRun(float* variance_rb, size_t variance_rb_size, unsigned int symbols) {
+        size_t off = flagsOffset(variance_rb_size) + sizeof(bool) * symbols;
+        off = (off + alignof(unsigned int) - 1) / alignof(unsigned int) * alignof(unsigned int);
+        return reinterpret_cast<unsigned int*>(reinterpret_cast<char*>(variance_rb) + off);
+    }
+    /*
+     * Sync aided burst re-decision (only for 10 samples per symbol, i.e. 4800 Bd at 48 kHz: DMR).
+     *
+     * The level calibration above follows the last 100 symbols. On a TDMA channel those symbols belong to different
+     * transmitters (repeater / single frequency repeater and the mobile in the other slot) with different carrier
+     * offsets, and the DC blocker in front adds a transient at every burst start. The calibration is therefore wrong
+     * for a large part of every burst.
+     * Here, every output symbol is delayed by SA_DELAY symbols. When a DMR sync pattern shows up in the soft values,
+     * the sampling phase (1/4 sample steps), DC and level of exactly this burst are measured on the 24 known sync
+     * symbols, and the 132 symbols of the burst are decided again. The following bursts of the same timeslot
+     * (288 symbols apart, up to 3 superframes or until the next sync) are re-decided as well, starting from the same values
+     * and refined by a decision directed fit over the burst.
+     */
+    constexpr int SA_SPS = 10;
+    constexpr int SA_RING = 8192;          // input samples kept (power of 2)
+    constexpr int SA_SYMS = 1024;          // symbols kept (power of 2)
+    constexpr int SA_DELAY = 134;          // output delay in symbols
+    constexpr int SA_WINS = 48;
+    constexpr int SA_BEFORE = 54;          // payload symbols before the sync
+    constexpr int SA_BURST = 132;
+    constexpr int SA_CHAIN = 18;           // bursts re-decided from one sync (3 superframes; refreshed by every new sync)
+    // sync acceptance: a sync where a running burst chain expects one is accepted with a relaxed correlation
+    // (continuous two-transmitter signals without gaps); an unexpected sync needs the strict correlation, so that
+    // noise cannot replace a correct chain near the sensitivity limit
+    constexpr float SA_CORR = 0.85f;       // candidate / expected sync (soft correlation)
+    constexpr float SA_MAXRES = 2.0f;      // expected sync: residual of the fit (in units of the inner level squared)
+    constexpr float SA_CORR_NEW = 0.92f;   // unexpected sync
+
+    struct SaWindow {
+        bool used;
+        int64_t q;          // symbol index of the sync / EMB start
+        double base;        // sample position of that symbol
+        float dc, a;        // dc and outer level
+        bool refit;
+    };
+
+    struct SyncAid {
+        float x[SA_RING];
+        int64_t nsamp;
+        int64_t pos[SA_SYMS];
+        float soft[SA_SYMS];
+        unsigned char sym[SA_SYMS];
+        int64_t nsym;
+        int64_t candidate;
+        float candidateCorr;
+        int candidatePattern;
+        int64_t lastSync;
+        SaWindow win[SA_WINS];
+    };
+
+    const signed char saPatterns[8][24] = {
+        { 1,3,3,3,1,3,3,1,1,1,3,1,3,1,1,1,1,3,3,1,3,3,3,1 }, { 3,1,1,1,3,1,1,3,3,3,1,3,1,3,3,3,3,1,1,3,1,1,1,3 },
+        { 1,3,1,1,1,1,3,3,3,1,1,3,3,1,3,3,1,3,1,1,3,3,1,3 }, { 3,1,3,3,3,3,1,1,1,3,3,1,1,3,1,1,3,1,3,3,1,1,3,1 },
+        { 1,1,3,1,1,1,1,3,1,3,3,3,1,3,1,3,1,1,1,3,3,3,3,3 }, { 3,3,1,3,3,3,3,1,3,1,1,1,3,1,3,1,3,3,3,1,1,1,1,1 },
+        { 1,3,3,1,3,3,3,3,3,1,1,1,3,3,1,1,1,1,3,1,1,1,3,3 }, { 3,1,1,3,1,1,1,1,1,3,3,3,1,1,3,3,3,3,1,3,3,3,1,1 },
+    };
+    inline float saLevel(unsigned char code) {
+        static const float lv[4] = { 1.0f, 3.0f, -1.0f, -3.0f };
+        return lv[code & 3];
+    }
+    inline float patLevel(int k, int i) { return saPatterns[k][i] == 1 ? 3.0f : -3.0f; }
+
+    size_t syncAidOffset(size_t variance_rb_size, unsigned int symbols) {
+        size_t size = flagsOffset(variance_rb_size) + sizeof(bool) * symbols;
+        size = (size + alignof(unsigned int) - 1) / alignof(unsigned int) * alignof(unsigned int) + sizeof(unsigned int);
+        return (size + 15) / 16 * 16;
+    }
+    SyncAid* syncAid(float* variance_rb, size_t variance_rb_size, unsigned int symbols) {
+        return reinterpret_cast<SyncAid*>(reinterpret_cast<char*>(variance_rb) + syncAidOffset(variance_rb_size, symbols));
+    }
+
+    float* allocateVariance(size_t variance_rb_size, unsigned int symbols) {
+        size_t size = syncAidOffset(variance_rb_size, symbols) + sizeof(SyncAid);
+        auto rb = (float*) calloc(1, size);
+        bool* flags = acceptedFlags(rb, variance_rb_size);
+        for (unsigned int i = 0; i < symbols; i++) flags[i] = true;
+        SyncAid* sa = new (syncAid(rb, variance_rb_size, symbols)) SyncAid();
+        sa->lastSync = -1000;
+        sa->candidate = -1;
+        return rb;
+    }
+
+    // soft value of a symbol starting at (fractional) sample t: mean over the evaluation range, linear interpolation
+    float saSoft(const SyncAid* sa, double t, unsigned int lo, unsigned int hi) {
+        float sum = 0;
+        for (unsigned int i = lo; i < hi; i++) {
+            double u = t + i;
+            int64_t k = (int64_t) std::floor(u);
+            float f = (float) (u - (double) k);
+            if (k < sa->nsamp - SA_RING + 1 || k + 1 >= sa->nsamp) return NAN;
+            float a = sa->x[k & (SA_RING - 1)], b = sa->x[(k + 1) & (SA_RING - 1)];
+            sum += a + (b - a) * f;
+        }
+        return sum / (float) (hi - lo);
+    }
+    // least squares v = g * level + dc; returns normalized residual
+    float saFit(const float* lv, const float* v, int n, float& g, float& dc) {
+        float ml = 0, mv = 0;
+        for (int i = 0; i < n; i++) { ml += lv[i]; mv += v[i]; }
+        ml /= n; mv /= n;
+        float cov = 0, var = 0;
+        for (int i = 0; i < n; i++) { cov += (lv[i] - ml) * (v[i] - mv); var += (lv[i] - ml) * (lv[i] - ml); }
+        if (var <= 0) { g = 0; dc = mv; return INFINITY; }
+        g = cov / var; dc = mv - g * ml;
+        if (g <= 0) return INFINITY;
+        float r = 0;
+        for (int i = 0; i < n; i++) { float e = v[i] - (g * lv[i] + dc); r += e * e; }
+        return r / (g * g);
+    }
+    inline unsigned char saDecide(float v, float dc, float g) {
+        // g = inner level (outer = 3 g)
+        float u = (v - dc) / g;
+        if (u >= 0) return u >= 2 ? 1 : 0;
+        return u <= -2 ? 3 : 2;
+    }
+
+    void saProcessWindow(SyncAid* sa, SaWindow& w, int64_t released, unsigned int lo, unsigned int hi) {
+        // first symbol of the burst: the stored symbol whose start is closest to the expected sample position
+        double start = w.base - (double) SA_BEFORE * SA_SPS;
+        int64_t a = w.q - SA_BEFORE, bestA = -1; double bestDist = 1e9;
+        for (int64_t k = a - 4; k <= a + 4; k++) {
+            if (k < 0 || k > sa->nsym - 1 || k < sa->nsym - SA_SYMS) continue;
+            double dist = std::fabs((double) sa->pos[k & (SA_SYMS - 1)] - start);
+            if (dist < bestDist) { bestDist = dist; bestA = k; }
+        }
+        if (bestA < 0 || bestDist > SA_SPS / 2 + 3) return;
+        a = bestA;
+        float v[SA_BURST], lv[SA_BURST], best[SA_BURST];
+        unsigned char code[SA_BURST];
+        float g = w.a / 3.0f, dc = w.dc;
+        if (!w.refit) {
+            for (int i = 0; i < SA_BURST; i++) {
+                best[i] = saSoft(sa, start + i * SA_SPS, lo, hi);
+                if (std::isnan(best[i])) return;
+            }
+        } else {
+            float bestR = INFINITY, bestG = 0, bestDc = 0;
+            for (int s = -8; s <= 8; s++) {
+                double t0 = start + s * 0.25;
+                bool ok = true;
+                for (int i = 0; i < SA_BURST && ok; i++) {
+                    v[i] = saSoft(sa, t0 + i * SA_SPS, lo, hi);
+                    if (std::isnan(v[i])) ok = false;
+                    lv[i] = saLevel(saDecide(v[i], w.dc, w.a / 3.0f));
+                }
+                if (!ok) continue;
+                float g2, dc2;
+                float r = saFit(lv, v, SA_BURST, g2, dc2);
+                if (r < bestR) { bestR = r; bestG = g2; bestDc = dc2; std::copy(v, v + SA_BURST, best); }
+            }
+            if (!(bestR < INFINITY) || bestG <= 0) return;
+            g = bestG; dc = bestDc;
+        }
+        for (int i = 0; i < SA_BURST; i++) code[i] = saDecide(best[i], dc, g);
+        for (int i = 0; i < SA_BURST; i++) {
+            int64_t k = a + i;
+            if (k <= released || k >= sa->nsym) continue;
+            sa->sym[k & (SA_SYMS - 1)] = code[i];
+        }
+    }
+
+    // stores one demodulated symbol, runs sync detection and burst re-decision, returns the delayed symbol or -1
+    int saStep(SyncAid* sa, float soft, unsigned char code, int64_t pos, unsigned int lo, unsigned int hi) {
+        int64_t n = sa->nsym;
+        sa->pos[n & (SA_SYMS - 1)] = pos;
+        sa->soft[n & (SA_SYMS - 1)] = soft;
+        sa->sym[n & (SA_SYMS - 1)] = code;
+        sa->nsym = n + 1;
+        int64_t released = n - SA_DELAY;
+
+        // sync detection on the last 24 soft values (pearson correlation against the 8 DMR sync patterns)
+        if (n >= 23) {
+            float w[24], m = 0;
+            for (int i = 0; i < 24; i++) { w[i] = sa->soft[(n - 23 + i) & (SA_SYMS - 1)]; m += w[i]; }
+            m /= 24;
+            float nw = 0;
+            for (int i = 0; i < 24; i++) { w[i] -= m; nw += w[i] * w[i]; }
+            float bestC = -1; int bestK = -1;
+            if (nw > 0) {
+                for (int k = 0; k < 8; k++) {
+                    float pm = 0, c = 0, np = 0;
+                    for (int i = 0; i < 24; i++) pm += patLevel(k, i);
+                    pm /= 24;
+                    for (int i = 0; i < 24; i++) { float pl = patLevel(k, i) - pm; c += w[i] * pl; np += pl * pl; }
+                    c /= std::sqrt(nw * np);
+                    if (c > bestC) { bestC = c; bestK = k; }
+                }
+            }
+            // accept a candidate once the correlation has passed its maximum
+            if (sa->candidate >= 0 && (bestC < sa->candidateCorr || n - sa->candidate > 3)) {
+                int64_t p = sa->candidate - 23;   // first sync symbol
+                int k = sa->candidatePattern;
+                sa->candidate = -1;
+                bool expected = false;
+                for (auto& ow: sa->win) if (ow.used && std::llabs(ow.q - p) <= 4) expected = true;
+                float corrNeeded = expected ? SA_CORR : SA_CORR_NEW;
+                if (p - sa->lastSync > 20 && sa->candidateCorr >= corrNeeded) {
+                    double t0 = (double) sa->pos[p & (SA_SYMS - 1)];
+                    float bestR = INFINITY, bestG = 0, bestDc = 0; double bestD = 0;
+                    float lv[24], v[24];
+                    for (int i = 0; i < 24; i++) lv[i] = patLevel(k, i);   // +-3: fitted gain = inner level
+                    for (int s = -20; s <= 20; s++) {
+                        double d = s * 0.25;
+                        bool ok = true;
+                        for (int i = 0; i < 24 && ok; i++) {
+                            v[i] = saSoft(sa, t0 + d + i * SA_SPS, lo, hi);
+                            if (std::isnan(v[i])) ok = false;
+                        }
+                        if (!ok) continue;
+                        float g, dc;
+                        float r = saFit(lv, v, 24, g, dc);
+                        if (r < bestR) { bestR = r; bestG = g; bestDc = dc; bestD = d; }
+                    }
+                    if (bestR < (expected ? SA_MAXRES : INFINITY) && bestG > 0) {
+                        sa->lastSync = p;
+                        // new superframe windows replace older windows at the same positions
+                        for (int f = 0; f < SA_CHAIN; f++) {
+                            int64_t q = p + (int64_t) f * 288;
+                            for (auto& ow: sa->win) if (ow.used && std::llabs(ow.q - q) < 40) ow.used = false;
+                        }
+                        for (int f = 0; f < SA_CHAIN; f++) {
+                            for (auto& nw2: sa->win) {
+                                if (nw2.used) continue;
+                                nw2.used = true;
+                                nw2.q = p + (int64_t) f * 288;
+                                nw2.base = t0 + bestD + (double) f * 288 * SA_SPS;
+                                nw2.dc = bestDc;
+                                nw2.a = bestG * 3.0f;
+                                nw2.refit = f > 0;
+                                break;
+                            }
+                        }
+                    }
+                }
+            }
+            if (bestC > SA_CORR && (sa->candidate < 0 || bestC > sa->candidateCorr)) {
+                sa->candidate = n; sa->candidateCorr = bestC; sa->candidatePattern = bestK;
+            }
+        }
+
+        // re-decide bursts that are complete (+2 symbols margin for the timing search)
+        for (auto& w: sa->win) {
+            if (!w.used) continue;
+            if (n >= w.q + (SA_BURST - SA_BEFORE) + 1) {
+                saProcessWindow(sa, w, released, lo, hi);
+                w.used = false;
+            } else if (w.q - SA_BEFORE <= released) {
+                w.used = false;
+            }
+        }
+
+        if (released < 0) return -1;
+        return sa->sym[released & (SA_SYMS - 1)];
+    }
+}
+
 GfskDemodulator::GfskDemodulator(unsigned int samplesPerSymbol):
     samplesPerSymbol(samplesPerSymbol),
     lowestEval((int) roundf((float)samplesPerSymbol / 3)),
     highestEval((int) roundf((float)samplesPerSymbol * 2 / 3)),
-    variance_rb_size(VARIANCE_SYMBOLS * samplesPerSymbol),
-    variance_rb((float*) malloc(sizeof(float) * variance_rb_size))
-{}
+    variance_rb_size(TIMING_SYMBOLS * samplesPerSymbol),
+    variance_rb(allocateVariance(TIMING_SYMBOLS * samplesPerSymbol, TIMING_SYMBOLS))
+{
+    // volume_rb is not initialized in the class declaration: start from a defined (silent) state
+    std::fill(volume_rb, volume_rb + VOLUME_RB_SIZE, 0.0f);
+}
 
 GfskDemodulator::~GfskDemodulator() {
     free(variance_rb);
@@ -27,12 +320,36 @@ void GfskDemodulator::process() {
 
     float sum = 0.0f;
     float volume_sum = 0.0f;
+    float square_sum = 0.0f;
     for (size_t i = 0; i < samplesPerSymbol; i++) {
         float value = input[i];
         if (i >= lowestEval && i < highestEval) sum += value;
         volume_sum += value;
+        square_sum += value * value;
         variance_rb[variance_rb_pos + i] = value;
     }
+    float outer = std::max(std::fabs(max - center), std::fabs(min - center));
+    bool empty = sqrtf(square_sum / samplesPerSymbol) < EMPTY_RATIO * outer;
+    unsigned int* run = emptyRun(variance_rb, variance_rb_size, TIMING_SYMBOLS);
+    if (empty) {
+        if (++(*run) > EMPTY_MAX_RUN) empty = false;
+    } else {
+        *run = 0;
+    }
+    bool* accepted = acceptedFlags(variance_rb, variance_rb_size);
+    accepted[variance_rb_pos / samplesPerSymbol] = !empty;
+    SyncAid* sa = samplesPerSymbol == SA_SPS ? syncAid(variance_rb, variance_rb_size, TIMING_SYMBOLS) : nullptr;
+    int64_t symbolPos = 0;
+    if (sa != nullptr) {
+        symbolPos = sa->nsamp;
+        int adv = (int) samplesPerSymbol + variance_offset;
+        for (int i = 0; i < adv; i++) {
+            float value = input[i];
+            if (!std::isfinite(value)) value = 0;
+            sa->x[(sa->nsamp + i) & (SA_RING - 1)] = value;
+        }
+        sa->nsamp += adv;
+    }
     reader->advance(samplesPerSymbol + variance_offset);
     // reset until next variance evaluation
     variance_offset = 0;
@@ -40,80 +357,93 @@ void GfskDemodulator::process() {
     variance_rb_pos += samplesPerSymbol;
     if (variance_rb_pos >= variance_rb_size) {
 
-        double vmin;
-        size_t vmin_pos;
+        // find the sample position with the largest spread across symbols (= centre of the eye) and steer the
+        // symbol window so that this position ends up in the middle of the evaluation range [lowestEval, highestEval).
+        // (originally the position of minimum variance was steered towards the window edges, which only has a
+        // dead band of +/- 1 sample and drifted noticeably on bursty signals)
+        double vmax = 0;
+        size_t vmax_pos = 0;
+
+        int rows = 0;
+        for (int k = 0; k < TIMING_SYMBOLS; k++) if (accepted[k]) rows++;
 
-        for (size_t i = 0; i < samplesPerSymbol; i++) {
-            //fprintf(stderr, "variance calc @ %i: ", i);
+        for (size_t i = 0; rows >= TIMING_SYMBOLS / 3 && i < samplesPerSymbol; i++) {
             float total = 0;
             int k;
-            for (k = 0; k < VARIANCE_SYMBOLS; k++) {
-                total += variance_rb[k * samplesPerSymbol + i];
+            for (k = 0; k < TIMING_SYMBOLS; k++) {
+                if (accepted[k]) total += variance_rb[k * samplesPerSymbol + i];
             }
-            double mean = total / VARIANCE_SYMBOLS;
-            //fprintf(stderr, "total: %i, mean: %.0f ", total, mean);
+            double mean = total / rows;
 
             double dsum = 0;
-            for (k = 0; k < VARIANCE_SYMBOLS; k++) {
-                dsum += pow(mean - variance_rb[k * samplesPerSymbol + i], 2);
+            for (k = 0; k < TIMING_SYMBOLS; k++) {
+                if (accepted[k]) dsum += pow(mean - variance_rb[k * samplesPerSymbol + i], 2);
             }
-            double variance = dsum / VARIANCE_SYMBOLS;
-            //fprintf(stderr, "variance: %.0f\n", variance);
+            double variance = dsum / rows;
 
-            if (i == 0 || variance < vmin) {
-                vmin = variance;
-                vmin_pos = i;
+            if (i == 0 || variance > vmax) {
+                vmax = variance;
+                vmax_pos = i;
             }
         }
 
-        if (vmin <= 0 || vmin > 5000000) {
-            // NOOP
-        } else if (vmin_pos > 0 && vmin_pos < samplesPerSymbol / 2) {
-            // variance indicates stepping to the left
-            variance_offset = +1;
-        } else if (vmin_pos >= samplesPerSymbol / 2 && vmin_pos < samplesPerSymbol - 1) {
-            // variance indicates stepping to the right
-            variance_offset = -1;
+        if (vmax > 0 && vmax < 5000000) {
+            double target = (double) (lowestEval + highestEval - 1) / 2;
+            if ((double) vmax_pos > target + 0.5) {
+                // eye centre is later than expected: step to the right
+                variance_offset = +1;
+            } else if ((double) vmax_pos < target - 0.5) {
+                // eye centre is earlier than expected: step to the left
+                variance_offset = -1;
+            }
         }
 
         variance_rb_pos %= variance_rb_size;
     }
 
-    float volume_average = volume_sum / samplesPerSymbol;
-    volume_rb[volume_rb_pos] = volume_average;
+    if (!empty) {
+        float volume_average = volume_sum / samplesPerSymbol;
+        volume_rb[volume_rb_pos] = volume_average;
 
-    volume_rb_pos += 1;
-    if (volume_rb_pos >= VOLUME_RB_SIZE) volume_rb_pos = 0;
+        volume_rb_pos += 1;
+        if (volume_rb_pos >= VOLUME_RB_SIZE) volume_rb_pos = 0;
 
-    calibrateAudio();
+        calibrateAudio();
+    }
 
     float average = sum / (highestEval - lowestEval);
 
+    unsigned char code;
     if (average > center) {
-        if (average > umid) {
-            *writer->getWritePointer() = 1;
-        } else {
-            *writer->getWritePointer() = 0;
-        }
+        code = average > umid ? 1 : 0;
     } else {
-        if (average < lmid) {
-            *writer->getWritePointer() = 3;
-        } else {
-            *writer->getWritePointer() = 2;
-        }
+        code = average < lmid ? 3 : 2;
     }
 
+    if (sa != nullptr) {
+        int out = saStep(sa, std::isfinite(average) ? average : 0.0f, code, symbolPos, lowestEval, highestEval);
+        if (out < 0) return;
+        code = (unsigned char) out;
+    }
+
+    *writer->getWritePointer() = code;
     writer->advance(1);
 }
 
 void GfskDemodulator::calibrateAudio() {
-    int i;
-    min = FLT_MAX, max = FLT_MIN;
-
-    for (i = 0; i < VOLUME_RB_SIZE; i++) {
-        if (volume_rb[i] < min) min = volume_rb[i];
-        if (volume_rb[i] > max) max = volume_rb[i];
-    }
+    // Robust level estimation: use the 10th / 90th percentile of the recent symbol levels instead of the absolute
+    // minimum / maximum. Single outliers (noise between the bursts of a mobile station transmitting in one TDMA slot
+    // only, FM clicks) used to push the thresholds outwards, so that outer symbols (+3 / -3) got decoded as inner ones
+    // and the DMR sync was lost. With 4 equally likely levels, the 10th / 90th percentile still lies inside the outer
+    // level clusters, so continuous signals are calibrated the same way as before.
+    float sorted[VOLUME_RB_SIZE];
+    std::copy(volume_rb, volume_rb + VOLUME_RB_SIZE, sorted);
+    const int low = (int) (VOLUME_RB_SIZE * 0.1f);
+    const int high = (int) (VOLUME_RB_SIZE * 0.9f);
+    std::nth_element(sorted, sorted + low, sorted + VOLUME_RB_SIZE);
+    min = sorted[low];
+    std::nth_element(sorted, sorted + high, sorted + VOLUME_RB_SIZE);
+    max = sorted[high];
 
     center = (max + min) / 2;
 
diff --git a/src/rrc_filter/rrc_filter.cpp b/src/rrc_filter/rrc_filter.cpp
index 27f85e8..5a36f4f 100644
--- a/src/rrc_filter/rrc_filter.cpp
+++ b/src/rrc_filter/rrc_filter.cpp
@@ -1,21 +1,145 @@
 #include "rrc_filter.hpp"
+#include <cmath>
+#include <cstdlib>
+#include <new>
 
 using namespace Digiham::RrcFilter;
 
+/*
+ * Carrier-off blanking.
+ *
+ * Mobile stations in DMR simplex only transmit every other 30 ms and switch the carrier off in between. The FM
+ * demodulator output during those gaps is strong noise (|x| up to 1), while any 4FSK / C4FM / GMSK signal of the
+ * supported modes stays below BLANK_THRESHOLD (0.2 = 4.8 kHz deviation at 48 kHz; DMR peaks at ~0.15). Unfiltered, that noise leaks into the start of every burst through the filter and the level calibration.
+ * A sample is therefore replaced by 0 before filtering if at least BLANK_MIN_LOUD of the samples within
+ * +/- BLANK_HALF_WINDOW are above the threshold. Measured on real recordings behind the OpenWebRX channel filter
+ * (+/- 6.25 kHz): carrier-off noise has a median of 21 % such samples, while a strong DMR signal has none and even
+ * a continuous signal at the limit of decodability stays below 12 %. All signals are delayed by BLANK_HALF_WINDOW
+ * samples (1.6 ms).
+ *
+ * The state lives behind the filter delay line (allocated by this library) to keep the class layout unchanged.
+ */
+namespace {
+#ifndef BLANK_T
+#define BLANK_T 0.20f
+#endif
+#ifndef BLANK_H
+#define BLANK_H 75
+#endif
+#ifndef BLANK_N
+#define BLANK_N 22
+#endif
+    const float BLANK_THRESHOLD = BLANK_T;
+    const unsigned int BLANK_HALF_WINDOW = BLANK_H;
+    const unsigned int BLANK_WINDOW = 2 * BLANK_HALF_WINDOW + 1;
+    const unsigned int BLANK_MIN_LOUD = BLANK_N;
+
+    /*
+     * DC restoration for bursty signals.
+     *
+     * In OpenWebRX the FM demodulator output passes a DC blocker (csdr DcBlock, y = G * (x - x[-1]) + R * y[-1],
+     * R = 0.998) before it reaches this filter. With a continuous signal that is harmless. With a bursty signal
+     * (carrier on 30 ms / off 30 ms) the frequency offset of the transmitter appears as a DC step at the start of every
+     * burst, which the DC blocker turns into a decaying transient (~10 ms). Measured on real recordings this transient
+     * caused most of the remaining voice frame errors (first AMBE frame of every burst).
+     * As soon as carrier-off gaps are detected (blanking active within the last DC_BURSTY_HOLD samples), the DC blocker
+     * is inverted exactly, and the DC offset is removed with a slow average over signal samples only instead.
+     * Continuous signals (no blanking) are passed through unchanged.
+     */
+    const double DCB_R = 0.998;
+    const double DCB_GAIN = (1.0 + DCB_R) / 2.0;
+    const unsigned int DC_BURSTY_HOLD = 96000;      // 2 s at 48 kHz
+    const double DC_AVG_SAMPLES = 14400.0;          // 0.3 s of signal
+
+    struct BlankState {
+        float ring[BLANK_WINDOW] = { 0 };
+        double restored[BLANK_WINDOW] = { 0 };
+        unsigned int pos = 0;
+        unsigned int loud = 0;
+        // DC restoration
+        double lastInput = 0;
+        double integrator = 0;
+        double dc = 0;
+        double dcSamples = 0;
+        unsigned int sinceBlank = DC_BURSTY_HOLD;
+    };
+
+    size_t blankOffset(unsigned int nZeros) {
+        size_t bytes = sizeof(float) * (nZeros + 1);
+        size_t align = alignof(BlankState);
+        return (bytes + align - 1) / align * align;
+    }
+
+    BlankState* blankState(float* delay, unsigned int nZeros) {
+        return reinterpret_cast<BlankState*>(reinterpret_cast<char*>(delay) + blankOffset(nZeros));
+    }
+
+    float* allocateDelay(unsigned int nZeros) {
+        auto delay = (float*) calloc(1, blankOffset(nZeros) + sizeof(BlankState));
+        new (blankState(delay, nZeros)) BlankState();
+        return delay;
+    }
+
+    inline bool isLoud(float v) {
+        return !(std::fabs(v) < BLANK_THRESHOLD);  // also catches NaN / inf
+    }
+}
+
 RrcFilter::RrcFilter(unsigned int nZeros, double gain, const float coeffs[]):
     nZeros(nZeros),
     gain(gain),
     coeffs(coeffs),
-    delay((float*) malloc(sizeof(float) * (nZeros + 1)))
+    delay(allocateDelay(nZeros))
 {}
 
 RrcFilter::~RrcFilter() {
+    blankState(delay, nZeros)->~BlankState();
     free(delay);
 }
 
 void RrcFilter::process(float* input, float* output, size_t length) {
+    BlankState* b = blankState(delay, nZeros);
     for (size_t i = 0; i < length; i++) {
-        output[i] = filter(input[i]);
+        float in = input[i];
+        if (!std::isfinite(in)) in = 0.0f;
+
+        // exact inverse of the upstream DC blocker (restores the DC that was removed, up to a constant)
+        b->integrator += ((double) in - DCB_R * b->lastInput) / DCB_GAIN;
+        b->lastInput = in;
+
+        // sliding window of BLANK_WINDOW samples, the output sample is the one in the middle
+        float leaving = b->ring[b->pos];
+        if (isLoud(leaving)) b->loud--;
+        b->ring[b->pos] = in;
+        b->restored[b->pos] = b->integrator;
+        if (isLoud(in)) b->loud++;
+        b->pos = (b->pos + 1) % BLANK_WINDOW;
+        unsigned int centrePos = (b->pos + BLANK_HALF_WINDOW) % BLANK_WINDOW;
+        float centre = b->ring[centrePos];
+
+        bool blank = b->loud >= BLANK_MIN_LOUD;
+        if (blank) {
+            b->sinceBlank = 0;
+        } else if (b->sinceBlank < DC_BURSTY_HOLD) {
+            b->sinceBlank++;
+        }
+        bool bursty = b->sinceBlank < DC_BURSTY_HOLD;
+
+        float value;
+        if (blank) {
+            value = 0.0f;
+        } else if (bursty) {
+            double restored = b->restored[centrePos];
+            // running mean over signal samples, converging to an average over DC_AVG_SAMPLES
+            if (b->dcSamples < DC_AVG_SAMPLES) b->dcSamples += 1.0;
+            b->dc += (restored - b->dc) / b->dcSamples;
+            value = (float) (restored - b->dc);
+        } else {
+            // continuous signal: unchanged; restart the DC average for the next bursty period
+            b->dcSamples = 0;
+            value = centre;
+        }
+        output[i] = filter(value);
     }
 }
 
@@ -83,33 +207,56 @@ NarrowRrcFilter::NarrowRrcFilter():
               })
 {}
 
-/* Digital filter designed by mkfilter/mkshape/gencode   A.J. Fisher
-   Command line: ./mkshape -r 6e-02 2.0e-01 81 -w -l */
-
+/*
+ * Matched filter for 4800 Bd 4FSK / C4FM (DMR, YSF) at 48 kHz: root raised cosine, roll-off 0.2,
+ * 161 taps (16 symbols), 10 samples per symbol.
+ * The previous filter (mkshape -r 6e-02 2.0e-01 81) had its -6 dB point (of RRC^2) at 2761 Hz instead of 2400 Hz,
+ * i.e. it did not match a 4800 Bd transmitter: 2-3 % inter-symbol interference and a wider noise bandwidth.
+ * Measured on real DMR recordings near the reception threshold: 15-25 % fewer corrected bits per AMBE frame.
+ */
 WideRrcFilter::WideRrcFilter():
-    RrcFilter(80, 8.337797030e+00,
+    RrcFilter(160, 9.512942840e+00,
               (const float[]) {
-                      -0.0008938217, -0.0002609230, +0.0005898982, +0.0016095188,
-                      +0.0026805019, +0.0035892828, +0.0040255371, +0.0036242975,
-                      +0.0020553299, -0.0008516117, -0.0049736668, -0.0097942071,
-                      -0.0143781385, -0.0174576799, -0.0176417629, -0.0137316693,
-                      -0.0050921107, +0.0080011038, +0.0241300735, +0.0407081846,
-                      +0.0542175970, +0.0607228306, +0.0566126484, +0.0394623171,
-                      +0.0088613798, -0.0329693214, -0.0809351463, -0.1273151201,
-                      -0.1625361486, -0.1764143887, -0.1597076656, -0.1057455528,
-                      -0.0118628528, +0.1196309860, +0.2811569136, +0.4603559944,
-                      +0.6413467573, +0.8066010425, +0.9391765221, +1.0249723677,
-                      +1.0546584365, +1.0249723677, +0.9391765221, +0.8066010425,
-                      +0.6413467573, +0.4603559944, +0.2811569136, +0.1196309860,
-                      -0.0118628528, -0.1057455528, -0.1597076656, -0.1764143887,
-                      -0.1625361486, -0.1273151201, -0.0809351463, -0.0329693214,
-                      +0.0088613798, +0.0394623171, +0.0566126484, +0.0607228306,
-                      +0.0542175970, +0.0407081846, +0.0241300735, +0.0080011038,
-                      -0.0050921107, -0.0137316693, -0.0176417629, -0.0174576799,
-                      -0.0143781385, -0.0097942071, -0.0049736668, -0.0008516117,
-                      +0.0020553299, +0.0036242975, +0.0040255371, +0.0035892828,
-                      +0.0026805019, +0.0016095188, +0.0005898982, -0.0002609230,
-                      -0.0008938217,
-
+                      -0.0027651057, -0.0004390136, +0.0020116601, +0.0042529668,
+                      +0.0059672692, +0.0068986573, +0.0068917827, +0.0059183227,
+                      +0.0040867302, +0.0016330408, -0.0011069417, -0.0037411357,
+                      -0.0058750320, -0.0071688430, -0.0073900213, -0.0064534099,
+                      -0.0044425678, -0.0016080667, +0.0016584704, +0.0048724883,
+                      +0.0075214335, +0.0091384447, +0.0093749676, +0.0080619269,
+                      +0.0052499439, +0.0012213075, -0.0035302140, -0.0083514883,
+                      -0.0125094088, -0.0152888020, -0.0160968671, -0.0145603099,
+                      -0.0106011941, -0.0044792549, +0.0032081004, +0.0115719656,
+                      +0.0195223335, +0.0258947585, +0.0295998744, +0.0297782079,
+                      +0.0259405165, +0.0180740180, +0.0066975363, -0.0071463950,
+                      -0.0219675041, -0.0359687426, -0.0472407762, -0.0539909010,
+                      -0.0547813743, -0.0487488165, -0.0357761602, -0.0165918464,
+                      +0.0072225499, +0.0333258978, +0.0588109116, +0.0804843357,
+                      +0.0952098594, +0.1002806560, +0.0937824971, +0.0749064319,
+                      +0.0441724854, +0.0035327136, -0.0436672702, -0.0928754824,
+                      -0.1386613826, -0.1751609594, -0.1966021226, -0.1978630163,
+                      -0.1750098914, -0.1257604558, -0.0498234450, +0.0509247858,
+                      +0.1724514174, +0.3087734036, +0.4523473880, +0.5946137580,
+                      +0.7266496199, +0.8398739160, +0.9267417127, +0.9813645750,
+                      +1.0000000000, +0.9813645750, +0.9267417127, +0.8398739160,
+                      +0.7266496199, +0.5946137580, +0.4523473880, +0.3087734036,
+                      +0.1724514174, +0.0509247858, -0.0498234450, -0.1257604558,
+                      -0.1750098914, -0.1978630163, -0.1966021226, -0.1751609594,
+                      -0.1386613826, -0.0928754824, -0.0436672702, +0.0035327136,
+                      +0.0441724854, +0.0749064319, +0.0937824971, +0.1002806560,
+                      +0.0952098594, +0.0804843357, +0.0588109116, +0.0333258978,
+                      +0.0072225499, -0.0165918464, -0.0357761602, -0.0487488165,
+                      -0.0547813743, -0.0539909010, -0.0472407762, -0.0359687426,
+                      -0.0219675041, -0.0071463950, +0.0066975363, +0.0180740180,
+                      +0.0259405165, +0.0297782079, +0.0295998744, +0.0258947585,
+                      +0.0195223335, +0.0115719656, +0.0032081004, -0.0044792549,
+                      -0.0106011941, -0.0145603099, -0.0160968671, -0.0152888020,
+                      -0.0125094088, -0.0083514883, -0.0035302140, +0.0012213075,
+                      +0.0052499439, +0.0080619269, +0.0093749676, +0.0091384447,
+                      +0.0075214335, +0.0048724883, +0.0016584704, -0.0016080667,
+                      -0.0044425678, -0.0064534099, -0.0073900213, -0.0071688430,
+                      -0.0058750320, -0.0037411357, -0.0011069417, +0.0016330408,
+                      +0.0040867302, +0.0059183227, +0.0068917827, +0.0068986573,
+                      +0.0059672692, +0.0042529668, +0.0020116601, -0.0004390136,
+                      -0.0027651057
               })
 {}
\ No newline at end of file
EOF_PATCH
echo "+ Патч применён"

# --- FIX (v10.1): protobuf 3.21 из Ubuntu 24.04 при C++11 не создаёт
# шаблонные символы (TransparentSupport), которые есть в библиотеке из PPA.
# Без них проверка совместимости ниже не проходит. Поднимаем стандарт до C++17.
if grep -q 'set(CMAKE_CXX_STANDARD 11)' CMakeLists.txt; then
    sed -i 's/set(CMAKE_CXX_STANDARD 11)/set(CMAKE_CXX_STANDARD 17)/' CMakeLists.txt
    echo "+ Стандарт C++ поднят до 17 (совместимость с protobuf)"
fi

mkdir build && cd build
cmake .. -DCMAKE_BUILD_TYPE=Release -DCMAKE_PREFIX_PATH="$WORK/prefix" -DCsdr_DIR="$CSDR_CFG" -DCMAKE_SKIP_RPATH=ON -DCMAKE_CXX_FLAGS="-I$WORK/prefix/include" -DCMAKE_C_FLAGS="-I$WORK/prefix/include" -DCMAKE_SHARED_LINKER_FLAGS="-L$WORK/prefix/lib" >/dev/null
make -j"$(nproc)" digiham >/dev/null
NEW=$(find "$WORK/digiham/build" -name 'libdigiham.so.*' -type f | head -1)
[ -f "$NEW" ] || { echo "Сборка не дала библиотеку"; exit 1; }
echo "+ Собрано: $(basename "$NEW")"

if [ $BUILD_ONLY -eq 1 ]; then
    cp "$NEW" /tmp/ && echo "Готово (только сборка): /tmp/$(basename "$NEW")"
    exit 0
fi

if [ "$(basename "$NEW")" != "$(basename "$LIB")" ]; then
    echo "Имя собранной библиотеки $(basename "$NEW") не совпадает с установленной $(basename "$LIB"). Ничего не меняю."
    exit 1
fi

# проверка совместимости: в новой библиотеке должны быть все символы установленной
MISSING_SYMS=$(comm -23 <(nm -D --defined-only "$LIB" | awk '{print $3}' | sort -u) \
                        <(nm -D --defined-only "$NEW" | awk '{print $3}' | sort -u))
if [ -n "$MISSING_SYMS" ]; then
    echo "!!! Собранная библиотека несовместима с установленной (нет символов):"
    echo "$MISSING_SYMS" | head -20
    echo "Ничего не меняю."
    exit 1
fi
echo "+ Проверка совместимости символов пройдена"
if [ "$(readelf -d "$LIB" | grep NEEDED)" != "$(readelf -d "$NEW" | grep NEEDED)" ]; then
    echo "!!! Список зависимых библиотек отличается от установленной:"
    diff <(readelf -d "$LIB" | grep NEEDED) <(readelf -d "$NEW" | grep NEEDED) || true
    echo "Ничего не меняю."
    exit 1
fi
echo "+ Проверка зависимых библиотек пройдена"

# ---------- 5. Замена ----------
systemctl stop openwebrx
install -m 644 "$NEW" "$LIB"
ldconfig
apt-mark hold libdigiham0 >/dev/null
systemctl is-active --quiet codecserver && systemctl restart codecserver || true
systemctl start openwebrx
sleep 3
systemctl is-active --quiet openwebrx && echo "+ openwebrx запущен" || { echo "!!! openwebrx не стартовал, выполняю откат"; bash "$BK/restore.sh"; exit 1; }

# ---------- 6. Уборка ----------
if [ -n "$ADDED" ]; then
    apt-get remove -y --purge $ADDED >/dev/null || true
fi
md5sum "$LIB" > "$BK/md5-patched.txt"

echo
echo "Установка завершена. libdigiham0 зафиксирован (apt-mark hold), чтобы apt upgrade не вернул старую версию."
echo "Откат: sudo bash $BK/restore.sh"
