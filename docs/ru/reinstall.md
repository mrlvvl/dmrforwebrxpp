> Имена каталогов вида `YYYYMMDD-HHMMSS` — это дата и время создания резервной копии;
> свои смотрите командой `sudo ls -d /root/*backup-*`.

# Полная переустановка сервера OpenWebRX+ с DMR-патчами

Описание патча — в `description.md`.

## Комплект файлов (хранить у себя)

| Файл | Зачем |
|---|---|
| `description.md` | что делает патч, ограничения |
| `scripts/install-dmr-patch-v10.1.sh` | патч digiham (DMR: одиночные станции, DCDM, SFR, подстройка по пакетам, выбор слота, тембр) |
| `patches/digiham-dmr-v10.patch` | сам патч digiham (встроен в скрипт; отдельно — для ручной сборки) |
| `scripts/install-mbelib-patch-B.sh` | исправление mbelib (правило повтора кадров AMBE «B») |
| `scripts/install-softmbe.sh` | программный AMBE-декодер для codecserver (копия скрипта из codecserver-softmbe) |
| `tools/dmr-capture.py` | запись IQ канала с работающего OpenWebRX для анализа (нужен `python3-numpy`) |
| `owrx-server-backup-*.tgz` | **снимается с сервера**: настройки и библиотеки (часть A) |

---

## Часть A. Пока старый сервер работает: сохранить всё нужное

На сервере:
```bash
cd ~
apt-mark showhold > ~/holds.txt
dpkg -l | grep -E "openwebrx|digiham|csdr|codecserver|softmbe|mbe" > ~/owrx-packages.txt
sudo tar czf ~/owrx-server-backup-$(date +%Y%m%d).tgz \
    /etc/openwebrx /var/lib/openwebrx /etc/codecserver \
    /etc/apt/sources.list.d/openwebrx-plus.list /etc/apt/trusted.gpg.d/openwebrx-plus.gpg \
    /usr/lib/x86_64-linux-gnu/libdigiham.so.* /usr/lib/x86_64-linux-gnu/libmbe.so.* \
    /root/digiham-backup-YYYYMMDD-HHMMSS /root/mbelib-backup-YYYYMMDD-HHMMSS \
    ~/install-dmr-patch-v10.1.sh ~/install-mbelib-patch-B.sh ~/dmr-capture.py \
    ~/holds.txt ~/owrx-packages.txt
sudo chown $USER ~/owrx-server-backup-*.tgz
ls -lh ~/owrx-server-backup-*.tgz
```
На своём компьютере:
```bash
scp USER@SERVER:~/owrx-server-backup-*.tgz .
tar tzf owrx-server-backup-*.tgz | grep -E "settings.json|codecserver.conf|libdigiham|libmbe|restore.sh"
```

---

## Часть B. Установка новой системы

### 1. Ubuntu Server 24.04 LTS (x86_64)
```bash
sudo apt update && sudo apt full-upgrade && sudo reboot
```

### 2. Скопировать комплект на сервер
```bash
scp install-dmr-patch-v10.1.sh install-mbelib-patch-B.sh install-softmbe.sh dmr-capture.py owrx-server-backup-*.tgz ПОЛЬЗОВАТЕЛЬ@СЕРВЕР:~
```

### 3. Подключить репозиторий OpenWebRX+
Из резервной копии:
```bash
sudo tar xzf ~/owrx-server-backup-*.tgz -C / etc/apt/sources.list.d/openwebrx-plus.list etc/apt/trusted.gpg.d/openwebrx-plus.gpg
```
или заново (сверить с https://github.com/luarvique/ppa на момент установки):
```bash
curl -s https://luarvique.github.io/ppa/openwebrx-plus.gpg | sudo gpg --yes --dearmor -o /etc/apt/trusted.gpg.d/openwebrx-plus.gpg
sudo tee /etc/apt/sources.list.d/openwebrx-plus.list <<<"deb [signed-by=/etc/apt/trusted.gpg.d/openwebrx-plus.gpg] https://luarvique.github.io/ppa/noble ./"
```

### 4. Установить OpenWebRX+
```bash
sudo apt update
sudo apt install openwebrx
```

### 5. Пометить пакеты OpenWebRX+ установленными вручную
(иначе `install-softmbe.sh`, который в конце делает autoremove, может удалить часть из них, например `csdr-cwskimmer`)
```bash
grep -h '^Package:' /var/lib/apt/lists/*luarvique*_Packages | awk '{print $2}' | sort -u > /tmp/owrx.pkgs
dpkg-query -W -f='${Package}\n' | sort -u | comm -12 - /tmp/owrx.pkgs | xargs -r sudo apt-mark manual >/dev/null
```

### 6. Программный AMBE-декодер (softmbe)
```bash
sudo bash ~/install-softmbe.sh
sudo reboot
```
Проверка: в `/etc/codecserver/codecserver.conf` есть `[device:softmbe]`.

### 7. Вернуть настройки
```bash
sudo systemctl stop openwebrx
sudo tar xzf ~/owrx-server-backup-*.tgz -C / etc/openwebrx var/lib/openwebrx
sudo systemctl start openwebrx
```
`/etc/codecserver` поверх нового не восстанавливать (его настроил `install-softmbe.sh`).
Проверить в браузере: устройства, профили, поправка частоты на месте; репитер DMR декодируется.

### 8. Патч digiham v10.1
```bash
sudo bash ~/install-dmr-patch-v10.1.sh 2>&1 | tee ~/dmr-patch.log
```
Нужен интернет (исходники digiham и csdr с GitHub). Если остановится из-за обновлений
`noble-security` — повторить с `--allow-security-updates`. Запишите путь к `restore.sh`.

### 9. Исправление mbelib (правило B)
`install-softmbe.sh` собрал **исходный** mbelib, поэтому исправление ставится заново:
```bash
sudo bash ~/install-mbelib-patch-B.sh 2>&1 | tee ~/mbelib-patch.log
```

### 10. Закрепить пакеты OpenWebRX+ и убрать остатки сборки
```bash
dpkg-query -W -f='${Package}\n' | sort -u | comm -12 - /tmp/owrx.pkgs | xargs -r sudo apt-mark hold
LC_ALL=C apt-get -s autoremove | grep ^Remv      # не должно быть пакетов OpenWebRX
sudo apt autoremove
```

### 11. Проверка
```bash
systemctl is-active openwebrx codecserver                        # active active
sudo md5sum -c $(ls -d /root/digiham-backup-* | tail -1)/md5-patched.txt   # ОК
apt-mark showhold | grep -c .                                    # больше 0
```
Приём: репитер DMR, одиночная станция напрямую (439,400), SFR (439,500).

---

## Если GitHub недоступен

Скрипты не соберутся (нужны исходники digiham, csdr, mbelib).
Если на новой системе **те же** версии (digiham 0.6.2), можно вручную поставить
библиотеки из архива:
```bash
sudo systemctl stop openwebrx codecserver
sudo cp /usr/lib/x86_64-linux-gnu/libdigiham.so.0.6.2 /root/libdigiham.so.0.6.2.orig
sudo cp /usr/lib/x86_64-linux-gnu/libmbe.so.1.3 /root/libmbe.so.1.3.orig
sudo tar xzf ~/owrx-server-backup-*.tgz -C / usr/lib/x86_64-linux-gnu/libdigiham.so.0.6.2 usr/lib/x86_64-linux-gnu/libmbe.so.1.3
sudo ldconfig && sudo apt-mark hold libdigiham0
sudo systemctl start codecserver openwebrx
```
Иначе — собрать digiham вручную и наложить `digiham-dmr-v10.patch` (`git apply`).
В архив попадёт та библиотека, которая стоит на сервере в момент снятия копии (сейчас v10.1 под digiham 0.6.11).

## Частота приёма
Поправка частоты RTL-SDR хранится в настройках устройства (восстанавливается из архива).
Цифровой сигнал на водопаде должен стоять по центру канала с точностью ±1 кГц.
