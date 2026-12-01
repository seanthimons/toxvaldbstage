"""Download one member of a remote zip using parallel HTTP range requests.

usage: parallel_member.py URL MEMBER OUTPATH [WORKERS] [CHUNK_MB]

Reads the central directory and local header with range requests, fetches the
member's compressed bytes in parallel chunks (with retries), inflates them,
and checks the CRC-32 against the zip directory before renaming into place.
"""
import concurrent.futures as cf
import io
import os
import struct
import sys
import time
import urllib.request
import zipfile
import zlib

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from remote_zip import RangeFile  # noqa: E402


def fetch(url, start, end, tries=6):
    for attempt in range(tries):
        try:
            req = urllib.request.Request(url, headers={"Range": f"bytes={start}-{end}"})
            with urllib.request.urlopen(req, timeout=120) as r:
                if r.status != 206:  # a 200 here would be the whole archive
                    raise IOError(f"server ignored Range request (HTTP {r.status})")
                data = r.read()
            if len(data) != end - start + 1:
                raise IOError(f"short read {len(data)} for {start}-{end}")
            return data
        except Exception as e:  # retry transient network failures
            if attempt == tries - 1:
                raise
            time.sleep(2 ** attempt)
            print(f"retry {start}-{end}: {e}", file=sys.stderr)


def main():
    url, member, out = sys.argv[1], sys.argv[2], sys.argv[3]
    workers = int(sys.argv[4]) if len(sys.argv) > 4 else 16
    chunk = int(sys.argv[5]) * 1024 * 1024 if len(sys.argv) > 5 else 32 * 1024 * 1024

    raw = RangeFile(url)
    zf = zipfile.ZipFile(io.BufferedReader(raw, buffer_size=1024 * 1024))
    info = zf.getinfo(member)
    header = fetch(url, info.header_offset, info.header_offset + 29)
    sig, *_rest = struct.unpack("<IHHHHHIIIHH", header)
    if sig != 0x04034B50:
        sys.exit("bad local header signature")
    name_len, extra_len = struct.unpack("<HH", header[26:30])
    start = info.header_offset + 30 + name_len + extra_len
    size = info.compress_size
    ranges = [(s, min(s + chunk, start + size) - 1) for s in range(start, start + size, chunk)]
    print(f"{member}: {size/1e6:.1f} MB compressed, {len(ranges)} chunks, {workers} workers", flush=True)

    if info.compress_type == zipfile.ZIP_DEFLATED:
        decomp = zlib.decompressobj(-15)
    elif info.compress_type == zipfile.ZIP_STORED:
        decomp = None
    else:
        sys.exit(f"unsupported compression {info.compress_type}")

    crc = 0
    written = 0
    tmp = out + ".part"
    os.makedirs(os.path.dirname(out) or ".", exist_ok=True)
    t0 = time.time()
    window = 2 * workers  # chunks in flight or waiting; caps memory if one chunk stalls
    with open(tmp, "wb") as dst, cf.ThreadPoolExecutor(workers) as pool:
        futures = {}
        for i in range(len(ranges)):  # consume in order so inflation streams
            for j in range(i, min(i + window, len(ranges))):
                if j not in futures:
                    futures[j] = pool.submit(fetch, url, *ranges[j])
            data = futures.pop(i).result()
            if decomp is not None:
                data = decomp.decompress(data)
            crc = zlib.crc32(data, crc)
            written += len(data)
            dst.write(data)
            if (i + 1) % 5 == 0 or i + 1 == len(ranges):
                rate = sum(e - s + 1 for s, e in ranges[: i + 1]) / 1e6 / (time.time() - t0)
                print(f"  {i+1}/{len(ranges)} chunks, {rate:.2f} MB/s", flush=True)
        if decomp is not None:
            tail = decomp.flush()
            crc = zlib.crc32(tail, crc)
            written += len(tail)
            dst.write(tail)
    if written != info.file_size or crc != info.CRC:
        sys.exit(f"verification failed: size {written}/{info.file_size}, crc {crc:08x}/{info.CRC:08x}")
    os.replace(tmp, out)
    print(f"ok: {out} ({written/1e6:.1f} MB, crc {crc:08x})")


if __name__ == "__main__":
    main()
