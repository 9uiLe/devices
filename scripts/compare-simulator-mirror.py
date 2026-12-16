#!/usr/bin/env python3
import argparse
import json
import subprocess


def main():
    parser = argparse.ArgumentParser(description="Compare simulator frame delivery with a continuous animation playing")
    parser.add_argument("udid")
    parser.add_argument("--baseline", help="Earlier devices executable with measure-mirror support")
    parser.add_argument("--cli", default=".build/release/devices")
    parser.add_argument("--seconds", default=4, type=int, choices=range(1, 61))
    parser.add_argument("--repeats", default=5, type=int, choices=range(1, 11))
    args = parser.parse_args()
    for run in range(1, args.repeats + 1):
        for label, cli in [("baseline", args.baseline), ("candidate", args.cli)]:
            if cli:
                result = subprocess.check_output([cli, "measure-mirror", f"simulator:{args.udid}", str(args.seconds)])
                print(json.dumps({"run": run, "build": label, **json.loads(result)}), flush=True)


if __name__ == "__main__":
    main()
