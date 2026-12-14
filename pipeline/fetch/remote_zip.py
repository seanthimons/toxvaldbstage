"""List or extract members of a remote zip using HTTP range requests.

usage: remote_zip.py URL list
       remote_zip.py URL get MEMBER OUTPATH
"""
import io
import shutil
import sys
import urllib.request
import zipfile


class RangeFile(io.RawIOBase):
    def __init__(self, url):
        self.url = url
        req = urllib.request.Request(url, method="HEAD")
        with urllib.request.urlopen(req) as r:
            self.size = int(r.headers["Content-Length"])
        self.pos = 0

    def seekable(self):
        return True

    def readable(self):
        return True

    def tell(self):
        return self.pos

    def seek(self, off, whence=0):
        if whence == 0:
            self.pos = off
        elif whence == 1:
            self.pos += off
        else:
            self.pos = self.size + off
        return self.pos

    def read(self, n=-1):
        if n is None or n < 0:
            n = self.size - self.pos
        if n == 0 or self.pos >= self.size:
            return b""
        end = min(self.pos + n, self.size) - 1
        req = urllib.request.Request(self.url, headers={"Range": f"bytes={self.pos}-{end}"})
        with urllib.request.urlopen(req) as r:
            if r.status != 206:  # a 200 here would be the whole archive
                raise IOError(f"server ignored Range request (HTTP {r.status})")
            data = r.read()
        self.pos += len(data)
        return data

    def readinto(self, b):
        data = self.read(len(b))
        b[: len(data)] = data
        return len(data)


def main():
    url, cmd = sys.argv[1], sys.argv[2]
    raw = RangeFile(url)
    zf = zipfile.ZipFile(io.BufferedReader(raw, buffer_size=8 * 1024 * 1024))
    if cmd == "list":
        for i in zf.infolist():
            method = {0: "stored", 8: "deflate"}.get(i.compress_type, str(i.compress_type))
            print(f"{i.file_size/1e6:10.1f} MB  {i.compress_size/1e6:10.1f} MB  {method:8}  {i.filename}")
    elif cmd == "get":
        member, out = sys.argv[3], sys.argv[4]
        with zf.open(member) as src, open(out, "wb") as dst:
            shutil.copyfileobj(src, dst, length=8 * 1024 * 1024)
    else:
        sys.exit(f"unknown command {cmd}")


if __name__ == "__main__":
    main()
