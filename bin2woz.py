#!/usr/bin/env python3
import argparse
from pathlib import Path


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Convert a flat binary to WozMon hex upload format."
    )
    parser.add_argument("input_bin", type=Path, help="Input binary file (e.g. forth6502.bin)")
    parser.add_argument(
        "-o", "--output", type=Path, default=Path("forth6502.woz"),
        help="Output WozMon text file (default: forth6502.woz)"
    )
    parser.add_argument(
        "-a", "--addr", type=lambda s: int(s, 0), default=0x0300,
        help="Load address in hex or decimal (default: 0x0300)"
    )
    parser.add_argument(
        "-w", "--width", type=int, default=16,
        help="Bytes per line (default: 16; use 8 if your terminal drops chars)"
    )
    args = parser.parse_args()

    data = args.input_bin.read_bytes()
    lines = []

    for offset in range(0, len(data), args.width):
        chunk = data[offset : offset + args.width]
        hex_bytes = " ".join(f"{b:02X}" for b in chunk)
        lines.append(f"{args.addr + offset:04X}: {hex_bytes}")

    # WozMon expects CR ($0D) line endings when streamed to the 6821 PIA
    args.output.write_bytes(("\r".join(lines) + "\r").encode("ascii"))
    print(f"Wrote {len(data)} bytes ({len(lines)} lines) to {args.output} at ${args.addr:04X}")


if __name__ == "__main__":
    main()