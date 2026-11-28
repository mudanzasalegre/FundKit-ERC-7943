#!/usr/bin/env python3
"""Deterministic arbitrary-precision reference vectors, no FFI or external inputs."""
from pathlib import Path
import argparse
import hashlib
import random

ROOT = Path(__file__).resolve().parents[1]
TARGET = ROOT / 'test/formal/math512.hex'
U = 2**256
M = U - 1


def generate():
    rng = random.Random(794323)
    cases = []
    edges = [0, 1, 2, 3, 10**6, 10**18, 10**36, 2**64-1, 2**128-1, 2**128, 2**255, M-1, M]
    for i, x in enumerate(edges):
        for j, y in enumerate(edges):
            p = x*y
            high = p >> 256
            # Exercise exact overflow threshold, powers of two, and odd divisors.
            d = [0, max(1, high), high+1, M, 1, 1 << ((i*13+j*19)%256)][(i+j)%6]
            cases.append((x,y,d))
    for i in range(256):
        x, y = rng.getrandbits(256), rng.getrandbits(256)
        high = (x*y)>>256
        d = [rng.randrange(1,U), high, high+1, 1 << rng.randrange(256), M, 0][i%6]
        cases.append((x,y,d))
    data = bytearray(); valid=0
    for x,y,d in cases:
        q = x*y//d if d else U
        ok = q < U
        valid += ok
        for v in (x,y,d,int(ok),q if ok else 0):
            data.extend(v.to_bytes(32,'big'))
    return '0x'+data.hex(), len(cases), valid


def main():
    parser=argparse.ArgumentParser(); parser.add_argument('--check',action='store_true'); args=parser.parse_args()
    value,count,valid=generate()
    if args.check:
        if not TARGET.is_file() or TARGET.read_bytes()!=value.encode():
            raise SystemExit('Reference vector fixture differs; regenerate and review')
    else:
        TARGET.write_bytes(value.encode())
    print(f'{count} vectors: {valid} exact quotients, {count-valid} expected reverts; SHA256 {hashlib.sha256(value.encode()).hexdigest()}')

if __name__=='__main__': main()
