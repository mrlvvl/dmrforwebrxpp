> Имена каталогов вида `YYYYMMDD-HHMMSS` — это дата и время создания резервной копии;
> свои смотрите командой `sudo ls -d /root/*backup-*`.

# Обновление OpenWebRX+ на сервере с пропатченным DMR-приёмом

Ubuntu 24.04, OpenWebRX+ (репозиторий luarvique).

## Что устанавливается

| Компонент | Файл |
|---|---|
| digiham v10.1 (DMR) | `/usr/lib/x86_64-linux-gnu/libdigiham.so.0.6.2` |
| mbelib, правило B | `/usr/lib/x86_64-linux-gnu/libmbe.so.1.3` |

Что делает патч и как откатиться — в `description.md`.

Проверка, что патчи стоят:
```bash
systemctl is-active openwebrx codecserver                                    # active active
sudo md5sum -c $(ls -d /root/digiham-backup-* | tail -1)/md5-patched.txt      # ОК
sudo md5sum -c /root/mbelib-backup-YYYYMMDD-HHMMSS/md5-patched.txt           # ОК
```

Все пакеты из репозитория OpenWebRX+ закреплены (`apt-mark showhold`), поэтому
системные обновления Ubuntu (`sudo apt update && sudo apt upgrade`) их не трогают.
`libmbe1` поставлен из локального пакета и через apt не обновляется.

Обновлять OpenWebRX **не обязательно**, если всё работает.

---

## Порядок обновления OpenWebRX+

### 1. Сохранить настройки
```bash
sudo tar czf ~/owrx-config-$(date +%Y%m%d).tgz /etc/openwebrx /var/lib/openwebrx /etc/codecserver
```

### 2. Вернуть исходный digiham
```bash
sudo bash /root/digiham-backup-YYYYMMDD-HHMMSS/restore.sh
```
mbelib трогать не нужно: обновление OpenWebRX его не заменяет.

### 3. Снять закрепление с пакетов OpenWebRX+
```bash
apt-mark showhold | xargs -r sudo apt-mark unhold
```

### 4. Обновить (сначала холостой прогон)
```bash
sudo apt update
LC_ALL=C apt-get -s full-upgrade | grep -E "^Remv"
```
Если в списке удаления нет `openwebrx`, `csdr`, `digiham`, `codecserver`:
```bash
sudo apt full-upgrade
cat /var/run/reboot-required 2>/dev/null && sudo reboot
```

### 5. Поставить патч digiham заново
Скрипт сам определит новые версии digiham и csdr.
```bash
sudo bash ~/install-dmr-patch-v10.1.sh 2>&1 | tee ~/dmr-patch-$(date +%Y%m%d).log
```
- Если остановится из-за обновлений из `noble-security` — повторить с `--allow-security-updates`.
- Запишите путь к `restore.sh` из конца лога (откат к исходному digiham **новой** версии).
- Предупреждения компилятора — норма; важны только строки `error` и `!!!`.

### 6. Проверить mbelib
```bash
sudo md5sum -c /root/mbelib-backup-YYYYMMDD-HHMMSS/md5-patched.txt
```
`ОК` — исправленный mbelib на месте. Если `FAILED` (обновление переустановило `libmbe1`) — снова:
```bash
sudo bash ~/install-mbelib-patch-B.sh 2>&1 | tee ~/mbelib-patch-$(date +%Y%m%d).log
```

### 7. Снова закрепить пакеты OpenWebRX+
```bash
grep -h '^Package:' /var/lib/apt/lists/*luarvique*_Packages | awk '{print $2}' | sort -u > /tmp/owrx.pkgs
dpkg-query -W -f='${Package}\n' | sort -u | comm -12 - /tmp/owrx.pkgs | xargs -r sudo apt-mark manual >/dev/null
dpkg-query -W -f='${Package}\n' | sort -u | comm -12 - /tmp/owrx.pkgs | xargs -r sudo apt-mark hold
```

### 8. Убрать остатки сборки
```bash
LC_ALL=C apt-get -s autoremove | grep ^Remv     # не должно быть пакетов OpenWebRX
sudo apt autoremove
```

### 9. Проверить приём
DMR через репитер, одиночная станция напрямую, SFR.

---

## Если патч не собрался на новой версии

Система работает с исходным digiham новой версии: репитеры работают, SFR и одиночные
станции хуже или не декодируются. Скрипт ничего не меняет, пока сборка и проверки не пройдены.
Патч проверен в эфире на digiham 0.6.2. На 0.6.11 скрипт v10.1 накладывает патч, поднимает стандарт
C++ до 17 и собирает библиотеку; подробности — в `after-update.md`.
