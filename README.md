# DMR for OpenWebRX+ (digiham DMR patch)

**[Русский](#русский)** | **[English](#english)**

Патч для библиотеки **digiham**, на которой в [OpenWebRX+](https://github.com/luarvique/openwebrx) держится приём DMR.
Расширяет приём: не только обычный репитер, но и одиночные станции (симплекс, MS) и одночастотный репитер (SFR, DCDM).
A patch for the **digiham** library that handles DMR reception in [OpenWebRX+](https://github.com/luarvique/openwebrx):
it adds reception of single mobile stations (simplex, MS) and single-frequency repeaters (SFR, DCDM), not only the usual repeater.

---

## Русский

### Что это

Патч заменяет **только** один файл — `libdigiham.so` (обработка DMR). Пакеты, настройки OpenWebRX+ и остальные
режимы не трогаются. Проверено на Ubuntu 24.04 x86_64 с OpenWebRX+ из репозитория
[luarvique](https://github.com/luarvique/ppa): digiham 0.6.2 (OpenWebRX+ 1.2.103) и digiham 0.6.11 (OpenWebRX+ 1.2.132).

Вместе с патчем идёт отдельный небольшой скрипт для **mbelib** (программный AMBE-декодер драйвера softmbe в codecserver):
он меняет правило повтора кадров AMBE, из-за которого были слышны разрывы звука.

### Что даёт патч digiham

- **Приём без репитера и через SFR.** Одиночные станции (MS-синхрослово, симплекс) и прямой режим TDMA DCDM
  (синхрослова TS1/TS2) декодируются — исходный digiham понимал только сигнал обычного репитера.
- **Одночастотный репитер (SFR).** Первые 11–13 символов своего пакета SFR заменяет заполнителем, пока выходит
  на режим передатчик. Патч распознаёт заполнитель и восстанавливает первый голосовой кадр (декодирование со
  стираниями по кодам Голея, при неоднозначности — по плавности высоты тона). Проверено с AnyTone.
- **Подстройка демодулятора 4FSK по каждому пакету** — по 24 известным символам синхрослова DMR измеряются
  момент отсчёта, сдвиг частоты и уровень именно этого пакета, и символы пакета решаются заново.
- **Выбор таймслота для звука по качеству приёма** (доля кадров AMBE без ошибок), с небольшим приоритетом SFR.
  Переключение — только если другой слот стабильно лучше.
- **Фильтры и звук:** согласованный RRC-фильтр 4800 Бод (α 0,2, 161 отвод), обнуление шума в паузах без несущей,
  коррекция тембра после вокодера (срез ниже 300 Гц, подъём +6 дБ выше 1,2 кГц).
- **Исправлена ошибка исходного digiham** — неинициализированная калибровка демодулятора при старте.

### Состав репозитория

```
.
├── README.md
├── LICENSE                          GPL-3.0
├── scripts/
│   ├── install-dmr-patch-v10.1.sh   сборка и установка патча digiham (бэкап и откат встроены)
│   ├── install-mbelib-patch-B.sh    исправление mbelib: правило повтора кадров AMBE «B»
│   └── install-softmbe.sh           программный AMBE-декодер для codecserver (копия скрипта из codecserver-softmbe)
├── patches/
│   └── digiham-dmr-v10.patch        сам патч (тот же, что встроен в install-dmr-patch-v10.1.sh)
├── tools/
│   └── dmr-capture.py               запись IQ одного канала с работающего OpenWebRX для анализа
└── docs/ru/
    ├── description.md               подробное описание патча, ограничения
    ├── reinstall.md                 полная переустановка сервера с нуля
    ├── update.md                    как обновить OpenWebRX+ и вернуть патчи
    └── after-update.md              что делать после обновления digiham (версия 10.1, C++17)
```

Документы в `docs/ru` — на русском языке; краткое описание по-английски — в разделе [English](#english) ниже.

### Требования

- Ubuntu 24.04 x86_64, OpenWebRX+ из репозитория [luarvique](https://github.com/luarvique/ppa).
- Для голоса DMR — программный AMBE-декодер
  [codecserver-softmbe](https://github.com/knatterfunker/codecserver-softmbe) (он же ставит `libmbe1`).
  Без него DMR не звучит; патч digiham ставится и без него, но проверить приём голоса не получится.
- Доступ в интернет на время установки: скрипты скачивают исходники `csdr`, `digiham`, `mbelib` с GitHub.
- `sudo` (сборка и замена библиотек в `/usr/lib/x86_64-linux-gnu`).

### Установка

```bash
git clone https://github.com/mrlvvl/dmrforwebrxpp.git
cd dmrforwebrxpp

# 1. (если codecserver-softmbe ещё не установлен)
sudo bash scripts/install-softmbe.sh
sudo reboot

# 2. патч digiham
sudo bash scripts/install-dmr-patch-v10.1.sh 2>&1 | tee ~/dmr-patch.log

# 3. исправление mbelib (ставить ПОСЛЕ codecserver-softmbe)
sudo bash scripts/install-mbelib-patch-B.sh 2>&1 | tee ~/mbelib-patch.log
```

Полезные параметры скриптов:

- `--build-only` — только собрать (в `/tmp`), ничего не устанавливать;
- `--allow-security-updates` — разрешить apt обновить зависимости сборки, но только из `noble-security`
  и без пакетов OpenWebRX+.

Если скрипт остановился с сообщением про пакеты, которые apt хочет обновить/удалить, — он ничего не меняет;
прочитайте вывод и при необходимости повторите с `--allow-security-updates`.

⚠️ **Скрипт mbelib ставится после softmbe**: `install-softmbe.sh` собирает исходный mbelib и перезаписывает
исправленный. После обновления OpenWebRX+ порядок такой же: сначала digiham, потом проверка/повтор mbelib.

### Проверка

```bash
systemctl is-active openwebrx codecserver                                    # active active
sudo md5sum -c $(ls -d /root/digiham-backup-* | tail -1)/md5-patched.txt      # ОК
```

В эфире: репитер DMR, одиночная станция напрямую, SFR.

### Что нового в версии 10.1

- Перед сборкой скрипт меняет в `CMakeLists.txt` digiham стандарт `CXX_STANDARD 11` на `17`.
  На digiham 0.6.11 с protobuf 3.21 из Ubuntu 24.04 при C++11 не создаются шаблонные символы
  `TransparentSupport`, которые есть в библиотеке из PPA, и проверка совместимости не проходит.
- Исправлена строка запуска `git apply` (в v10 она склеивалась с первой строкой патча).
- Сам патч `patches/digiham-dmr-v10.patch` не менялся.

### Откат

Каждая установка сохраняет предыдущую библиотеку в `/root/digiham-backup-ДАТА-ВРЕМЯ/` (или
`/root/mbelib-backup-ДАТА-ВРЕМЯ/`) и создаёт там `restore.sh`:

```bash
ls -d /root/digiham-backup-* /root/mbelib-backup-*
sudo bash /root/digiham-backup-ДАТА-ВРЕМЯ/restore.sh
```

Самая ранняя копия `digiham-backup-*` — исходная библиотека до первого патча.

### Ограничения

- Результаты получены на записях с одного сервера и небольшого числа радиостанций.
- Демодулятор 4FSK, RRC-фильтр и фильтр голоса общие с другими цифровыми режимами (YSF, NXDN, D-Star, P25);
  на настоящих сигналах этих режимов патч не проверялся.
- Для сигналов 4800 Бод добавляется задержка около 28 мс.
- Если в обоих таймслотах одновременно идут разные разговоры, звучит один из них — тот, что лучше принимается.
- Приём в эфире проверялся на digiham 0.6.2. На 0.6.11 патч накладывается, собирается и проходит проверку
  символов и зависимостей; длительной проверки в эфире на 0.6.11 в документах нет.
- Патч накладывается на теги digiham 0.6.1, 0.6.2, 0.6.10 и 0.6.11 (проверено `git apply --check`).
  На более новых версиях может понадобиться адаптация под изменившийся исходник.

### Лицензия

Патч — модификация [digiham](https://github.com/jketterl/digiham) и распространяется под **GPL-3.0** (см. `LICENSE`).
Кодек AMBE может быть защищён патентами; проверьте правила своей страны перед использованием программного декодера.

---

## English

### What it is

The patch replaces **only** one file — `libdigiham.so` (DMR processing). Packages, OpenWebRX+ settings and other
digital modes are untouched. Tested on Ubuntu 24.04 x86_64 with OpenWebRX+ from the
[luarvique](https://github.com/luarvique/ppa) repository: digiham 0.6.2 (OpenWebRX+ 1.2.103) and
digiham 0.6.11 (OpenWebRX+ 1.2.132).

A small separate script patches **mbelib** (the AMBE vocoder behind the softmbe driver in codecserver):
it changes the AMBE frame repeat rule that caused audible dropouts.

### Features

- **Reception without a repeater and via SFR.** Single mobile stations (MS sync word, simplex) and TDMA direct mode
  (DCDM, TS1/TS2 sync words) are decoded — stock digiham only understood a conventional repeater signal.
- **Single-frequency repeater (SFR).** An SFR replaces the first 11–13 symbols of each of its bursts with filler
  while its transmitter ramps up. The patch detects the filler and reconstructs the first voice frame
  (erasure decoding of the Golay codes; when ambiguous, pitch continuity is used). Tested with AnyTone.
- **Per-burst 4FSK demodulator alignment** — the 24 known symbols of the DMR sync word are used to measure
  sampling phase, frequency offset and level of that exact burst, and the burst symbols are re-decided.
- **Quality-based timeslot selection** (share of error-free AMBE frames), with a slight preference for SFR.
  The decoder switches only when the other slot is consistently better.
- **Filters and audio:** matched 4800 Bd RRC filter (α 0.2, 161 taps), noise blanking in carrier-less gaps,
  tone correction after the vocoder (cut below 300 Hz, +6 dB above 1.2 kHz).
- **Fixes a bug of stock digiham** — uninitialised demodulator calibration at startup.

### Requirements

- Ubuntu 24.04 x86_64, OpenWebRX+ from the [luarvique](https://github.com/luarvique/ppa) repository.
- For DMR audio — the software AMBE decoder
  [codecserver-softmbe](https://github.com/knatterfunker/codecserver-softmbe) (it also installs `libmbe1`).
  Without it DMR produces no sound; the digiham patch itself can be installed without it.
- Internet access while installing: the scripts fetch `csdr`, `digiham` and `mbelib` sources from GitHub.
- `sudo` (build and replace libraries in `/usr/lib/x86_64-linux-gnu`).

### Installation

```bash
git clone https://github.com/mrlvvl/dmrforwebrxpp.git
cd dmrforwebrxpp

# 1. (if codecserver-softmbe is not installed yet)
sudo bash scripts/install-softmbe.sh
sudo reboot

# 2. digiham patch
sudo bash scripts/install-dmr-patch-v10.1.sh 2>&1 | tee ~/dmr-patch.log

# 3. mbelib fix (MUST be after codecserver-softmbe)
sudo bash scripts/install-mbelib-patch-B.sh 2>&1 | tee ~/mbelib-patch.log
```

Script options: `--build-only` builds into `/tmp` without installing; `--allow-security-updates` allows apt to
install build dependencies from `noble-security` only, never touching OpenWebRX+ packages.
Script messages and the detailed documents in `docs/ru` are in Russian.

⚠️ `install-mbelib-patch-B.sh` must run **after** `install-softmbe.sh`: the latter builds the stock mbelib and
overwrites the patched one. The same order applies after an OpenWebRX+ upgrade: digiham first, then re-check mbelib.

### Verify

```bash
systemctl is-active openwebrx codecserver                                    # active active
sudo md5sum -c $(ls -d /root/digiham-backup-* | tail -1)/md5-patched.txt      # OK
```

On air: a DMR repeater, a direct simplex station, an SFR.

### Version 10.1

- Before building, the script changes `CXX_STANDARD 11` to `17` in digiham's `CMakeLists.txt`.
  On digiham 0.6.11 with protobuf 3.21 shipped by Ubuntu 24.04, C++11 does not emit the template symbols
  `TransparentSupport` that the PPA library exports, so the symbol compatibility check fails.
- Fixed the `git apply` line (in v10 it was glued to the first line of the patch).
- The patch file `patches/digiham-dmr-v10.patch` itself is unchanged.

### Rollback

Every install keeps the previous library in `/root/digiham-backup-DATE-TIME/` (or
`/root/mbelib-backup-DATE-TIME/`) together with a `restore.sh`:

```bash
ls -d /root/digiham-backup-* /root/mbelib-backup-*
sudo bash /root/digiham-backup-DATE-TIME/restore.sh
```

The earliest `digiham-backup-*` holds the stock library from before the first patch.

### Limitations

- Results come from recordings made on one server with a small number of radios.
- The 4FSK demodulator, RRC filter and voice filter are shared with other digital modes (YSF, NXDN, D-Star, P25);
  the patch has not been tested on real signals of those modes.
- 4800 Bd signals get about 28 ms of extra delay.
- If both timeslots carry different conversations at once, only one is played — the one received better.
- On-air testing was done on digiham 0.6.2. On 0.6.11 the patch applies, builds and passes the symbol and
  dependency checks; the documents describe no long on-air run on 0.6.11.
- The patch applies cleanly to digiham tags 0.6.1, 0.6.2, 0.6.10 and 0.6.11 (checked with `git apply --check`).
  Newer releases may need adapting to a changed source tree.

### Licence and legal note

The patch is a modification of [digiham](https://github.com/jketterl/digiham) and is distributed under
**GPL-3.0** (see `LICENSE`). The AMBE codec may be covered by patents; check the rules of your country before
using a software decoder.

---

### Credits

- [OpenWebRX+](https://github.com/luarvique/openwebrx) and [digiham](https://github.com/luarvique/digiham) / [csdr](https://github.com/luarvique/csdr) — luarvique
- [digiham](https://github.com/jketterl/digiham) — Jakob Ketterl
- [codecserver-softmbe](https://github.com/knatterfunker/codecserver-softmbe) — knatterfunker
- [mbelib](https://github.com/szechyjs/mbelib) — szechyjs
