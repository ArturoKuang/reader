"""Sample a running Android Reader session without installing, launching or clearing the app."""
import argparse
import json
import re
import statistics
import subprocess
import time


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--serial", required=True, help="adb serial of the QA device")
    parser.add_argument("--samples", type=int, default=60)
    parser.add_argument("--interval", type=int, default=5, help="seconds per CPU sample")
    parser.add_argument("--max-cpu", type=float, help="mean CPU budget for Reader + WebViews + speech (100 = one core)")
    parser.add_argument("--max-growth", type=float, help="Reader RSS growth budget in MiB")
    parser.add_argument("--tts-package", default="com.google.android.tts")
    args = parser.parse_args()
    if args.samples < 2 or args.interval < 1:
        parser.error("use at least two samples of at least one second")

    def shell(*command):
        return subprocess.check_output(
            ["adb", "-s", args.serial, "shell", *command], text=True, timeout=args.interval + 20)

    start = time.monotonic()
    samples = []
    for _ in range(args.samples):
        # First top frame is cumulative. Only the second covers the requested interval.
        frame = shell("top", "-b", "-n", "2", "-d", str(args.interval), "-o", "PID,%CPU,RES,ARGS")
        if frame.count("Tasks:") < 2:
            raise SystemExit("Android top did not report two frames")
        cpu = {"reader": 0.0, "webviews": 0.0, "speech": 0.0}
        pid = None
        for line in frame.rsplit("Tasks:", 1)[1].splitlines():
            fields = line.split()
            if len(fields) < 4 or not fields[0].isdigit():
                continue
            process, percent, _, name = fields[:4]
            if name == "com.reader":
                pid = int(process)
                group = "reader"
            elif ":sandboxed_process" in name and "webview" in name:
                group = "webviews"
            elif name.split(":")[0] == args.tts_package:
                group = "speech"
            else:
                continue
            cpu[group] += float(percent.rstrip("%"))
        if not pid or (samples and samples[0]["pid"] != pid):
            raise SystemExit("Reader exited or restarted during measurement")
        rss = int(shell("ps", "-p", str(pid), "-o", "RSS").split()[-1]) / 1024
        thermal = re.search(r"Thermal Status:\s*(\d+)", shell("dumpsys", "thermalservice"))
        status = int(thermal[1]) if thermal else None
        sample = dict(seconds=round(time.monotonic() - start, 1), pid=pid, cpu=cpu,
                      reader_rss_mib=round(rss, 2), thermal_status=status)
        print(json.dumps(sample), flush=True)
        samples.append(sample)
        if status is not None and status >= 3:
            raise SystemExit("Device reported severe or higher thermal status")

    mean = statistics.mean(sum(s["cpu"].values()) for s in samples)
    growth = samples[-1]["reader_rss_mib"] - samples[0]["reader_rss_mib"]
    print(json.dumps(dict(mean_cpu_percent=round(mean, 2), reader_growth_mib=round(growth, 2))))
    if args.max_cpu is not None and mean > args.max_cpu:
        raise SystemExit("CPU budget exceeded")
    if args.max_growth is not None and growth > args.max_growth:
        raise SystemExit("RSS growth budget exceeded")


if __name__ == "__main__":
    main()
