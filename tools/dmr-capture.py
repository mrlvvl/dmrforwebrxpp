#!/usr/bin/env python3
"""
dmr-capture.py — запись IQ одного канала с работающего OpenWebRX (owrx_connector), не мешая ему.

Подключается к IQ-порту коннектора (float32 I/Q), переносит нужную частоту в ноль,
фильтрует и понижает частоту дискретизации примерно до 48 кГц, сохраняет:
  <out>.cf32   — IQ канала (complex float32, interleaved), пишется по ходу записи
  <out>.txt    — параметры записи (частота дискретизации, центр, смещение, уровни)

Ctrl+C останавливает запись и сохраняет всё, что уже записано.

Пример:
  python3 dmr-capture.py --port 57665 --center 439000000 --rate 2048000 --freq 439500000 --seconds 40 --out test1
"""
import argparse
import socket
import sys
import time

import numpy as np


def design_lowpass(num_taps, cutoff_norm):
    """Windowed-sinc FIR (Blackman), cutoff_norm = cutoff / samplerate."""
    n = np.arange(num_taps) - (num_taps - 1) / 2.0
    h = 2 * cutoff_norm * np.sinc(2 * cutoff_norm * n)
    h *= np.blackman(num_taps)
    h /= np.sum(h)
    return h.astype(np.float32)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--host", default="127.0.0.1")
    ap.add_argument("--port", type=int, required=True, help="IQ-порт rtl_connector/soapy_connector")
    ap.add_argument("--center", type=float, required=True, help="центральная частота SDR, Гц")
    ap.add_argument("--rate", type=float, required=True, help="частота дискретизации SDR, Гц")
    ap.add_argument("--freq", type=float, default=439500000, help="частота канала, Гц")
    ap.add_argument("--seconds", type=float, default=30)
    ap.add_argument("--out", default="capture")
    ap.add_argument("--target", type=float, default=48000, help="желаемая выходная частота дискретизации")
    args = ap.parse_args()

    offset = args.freq - args.center
    if abs(offset) > args.rate / 2 - 15000:
        sys.exit("Частота {:.0f} не попадает в полосу SDR (центр {:.0f}, полоса {:.0f})".format(
            args.freq, args.center, args.rate))

    decim = max(1, int(args.rate // args.target))
    out_rate = args.rate / decim
    num_taps = 11 * decim + 1
    taps = design_lowpass(num_taps, 12500.0 / args.rate)[::-1].copy()
    total_in = int(args.seconds * args.rate)

    print("Смещение {:+.0f} Гц, децимация {} -> {:.1f} Гц, фильтр {} отводов".format(
        offset, decim, out_rate, num_taps))

    sock = socket.create_connection((args.host, args.port), timeout=10)
    sock.settimeout(10)

    chunk_bytes = decim * 4096 * 8
    pending = b""
    buf = np.zeros(0, dtype=np.complex64)
    n_global = 0
    got = 0
    out_samples = 0
    power = []
    fout = open(args.out + ".cf32", "wb")
    t0 = time.time()
    last_print = 0.0

    try:
        while got < total_in:
            data = sock.recv(chunk_bytes)
            if not data:
                print("\nКоннектор закрыл соединение")
                break
            pending += data
            if len(pending) < chunk_bytes:
                continue
            usable = (len(pending) // 8) * 8
            raw, pending = pending[:usable], pending[usable:]

            x = np.frombuffer(raw, dtype=np.float32).view(np.complex64)
            n = np.arange(n_global, n_global + len(x), dtype=np.float64)
            x = x * np.exp(-2j * np.pi * offset * n / args.rate).astype(np.complex64)
            n_global += len(x)
            got += len(x)

            buf = np.concatenate([buf, x])
            if len(buf) >= num_taps:
                n_out = (len(buf) - num_taps) // decim + 1
                win = np.lib.stride_tricks.sliding_window_view(buf, num_taps)[0:n_out * decim:decim]
                y = (win @ taps).astype(np.complex64)
                y.tofile(fout)
                out_samples += len(y)
                power.append(float(np.mean(np.abs(y) ** 2)))
                buf = buf[n_out * decim:]

            now = time.time()
            if now - last_print > 0.5:
                last_print = now
                speed = (got / args.rate) / max(now - t0, 1e-3)
                sys.stdout.write("\r  записано {:.1f} из {:.0f} с, обработка x{:.1f} от реального времени  ".format(
                    got / args.rate, args.seconds, speed))
                sys.stdout.flush()
    except KeyboardInterrupt:
        print("\nОстановлено вручную, сохраняю записанное...")
    finally:
        fout.close()
        sock.close()

    if out_samples == 0:
        sys.exit("\nНет данных с порта {}".format(args.port))

    p = 10 * np.log10(np.array(power) + 1e-20)
    seconds = out_samples / out_rate
    with open(args.out + ".txt", "w") as f:
        f.write("rate={}\ncenter={}\nfreq={}\noffset={}\nsdr_rate={}\nseconds={:.2f}\n".format(
            out_rate, args.center, args.freq, offset, args.rate, seconds))
        f.write("power_db_min={:.1f}\npower_db_max={:.1f}\npower_db_median={:.1f}\n".format(
            p.min(), p.max(), np.median(p)))
        f.write("wallclock={:.1f}\n".format(time.time() - t0))
    print("\nГотово: {}.cf32 ({:.1f} МБ, {:.1f} с при {:.0f} Гц)".format(
        args.out, out_samples * 8 / 1e6, seconds, out_rate))
    print("Уровень канала: мин {:.1f} / медиана {:.1f} / макс {:.1f} дБ, время записи {:.1f} с".format(
        p.min(), np.median(p), p.max(), time.time() - t0))


if __name__ == "__main__":
    main()
