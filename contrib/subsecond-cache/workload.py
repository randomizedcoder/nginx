# Copyright (C) Dave Seddon

"""Measure HLS segment discovery through a shield and an edge on loopback.

The dates mode is a test, not a measurement: it runs the players once for
each row of DATE_ROWS, with the origin's Date field altered, and fails if
the Date changed what the caches did.
"""
import argparse
import concurrent.futures
import contextlib
import csv
import datetime
import email.utils
import http.client
import http.server
import json
import math
import random
import re
import shutil
import socket
import statistics
import subprocess
import sys
import tempfile
import threading
import time
import urllib.request
from pathlib import Path

POLICIES = {
    "zero": "max-age=0",
    "second": "max-age=1",
    "fine": "max-age=0, max-age-ms=200",
    "background": ("max-age=0, max-age-ms=200, stale-while-revalidate=0, "
                   "stale-while-revalidate-ms=200"),
}
CLOCK = time.monotonic

# A fine age is made of intervals each cache measures itself, so the Date
# an origin sends must not change it.  Each row runs the players against an
# origin whose Date is altered as "date" says: None leaves it alone,
# ("offset", seconds) moves it, ("raw", text) replaces it and ("absent",)
# removes it.  "expected" bounds what the players saw:
#
#   hit_ratio_min, hit_ratio_max   share of playlist reloads the edge
#                                  answered from its cache
#   age_ms_max                     largest Age-Ms on a playlist
#   discovery_p95_max_ms           publication to discovery, 95th percentile
#
# A cache that aged a response by its Date would reuse nothing in the rows
# with an old Date, and would label every playlist at least a second old.
REUSED = dict(hit_ratio_min=0.5, age_ms_max=999, discovery_p95_max_ms=1500)
DATE_ROWS = [
    dict(kind="positive", policy="fine", date=None,
         description="the origin's own Date: the edge reuses the playlist",
         expected=REUSED),
    dict(kind="positive", policy="fine", date=("offset", -3600),
         description="a Date an hour behind does not age the playlist",
         expected=REUSED),
    dict(kind="positive", policy="fine", date=("offset", 3600),
         description="a Date an hour ahead does not extend reuse",
         expected=REUSED),
    dict(kind="boundary", policy="fine", date=("offset", -1),
         description="a Date one second behind, five lifetimes, is still reused",
         expected=REUSED),
    dict(kind="corner", policy="fine",
         date=("raw", "Thu, 01 Jan 1970 00:00:10 GMT"),
         description="a Date in 1970 does not age the playlist",
         expected=REUSED),
    dict(kind="corner", policy="fine", date=("raw", "yesterday"),
         description="a Date that does not parse: reused as with one",
         expected=REUSED),
    dict(kind="corner", policy="fine", date=("absent",),
         description="no Date: reused as with one",
         expected=REUSED),
    dict(kind="negative", policy="zero", date=("offset", 3600),
         description="a Date an hour ahead does not make max-age=0 reusable",
         expected=dict(hit_ratio_max=0.0, discovery_p95_max_ms=1500)),
]


def wait_until(deadline):
    time.sleep(max(0, deadline - CLOCK()))


def port():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


def encode(media, count):
    subprocess.run([
        "ffmpeg", "-nostdin", "-loglevel", "error", "-f", "lavfi", "-i",
        "testsrc2=size=160x90:rate=25", "-t", str(count), "-c:v", "mpeg2video",
        "-g", "25", "-sc_threshold", "1000000000", "-f", "segment",
        "-segment_time", "1", "-segment_format", "mpegts", str(media / "%05d.ts"),
    ], check=True)
    if len(list(media.glob("*.ts"))) != count:
        raise RuntimeError("encoder did not produce one segment per second")


def publish(root, media, index):
    # Hard-link immutable segments before making their URIs discoverable.
    target = root / f"{index:05}.ts"
    target.hardlink_to(media / target.name)
    first = max(0, index - 5)
    text = ["#EXTM3U", "#EXT-X-VERSION:3", "#EXT-X-TARGETDURATION:1",
            f"#EXT-X-MEDIA-SEQUENCE:{first}"]
    for seq in range(first, index + 1):
        text.extend(["#EXTINF:1.000,", f"{seq:05}.ts"])
    tmp = root / "next.m3u8"
    tmp.write_text("\n".join(text) + "\n")
    tmp.replace(root / "live.m3u8")
    return CLOCK()


@contextlib.contextmanager
def server(directory, binary, locations):
    directory.mkdir()
    (directory / "logs").mkdir()
    listen = port()
    conf = directory / "nginx.conf"
    conf.write_text(f"""
daemon off;
worker_processes 1;
pid nginx.pid;
error_log logs/error.log notice;
events {{ worker_connections 1024; }}
http {{
    log_format events '$msec $uri $status $upstream_cache_status '
                      '$http_x_player_poll $sent_http_age $sent_http_age_ms';
    access_log logs/access.log events;
    proxy_cache_path cache keys_zone=demo:1m;
    server {{ listen 127.0.0.1:{listen}; {locations} }}
}}
""")
    proc = subprocess.Popen([binary, "-p", str(directory), "-c", str(conf)])
    try:
        for _ in range(100):
            if proc.poll() is not None:
                raise RuntimeError(f"nginx exited: {directory}")
            try:
                with socket.create_connection(("127.0.0.1", listen), 0.1):
                    break
            except OSError:
                time.sleep(0.03)
        else:
            raise TimeoutError(f"nginx startup: {directory}")
        yield f"http://127.0.0.1:{listen}"
    finally:
        if proc.poll() is None:
            proc.terminate()
        proc.wait(timeout=10)


def altered_date(date, received):
    """The Date field value to send in place of the origin's, or None."""
    if date[0] == "absent":
        return None
    if date[0] == "raw":
        return date[1]
    moved = (email.utils.parsedate_to_datetime(received)
             + datetime.timedelta(seconds=date[1]))
    return email.utils.format_datetime(moved, usegmt=True)


class DateShim(http.server.BaseHTTPRequestHandler):
    """Forwards a GET to the origin and alters only the Date of the reply."""
    protocol_version = "HTTP/1.1"

    def do_GET(self):
        upstream = http.client.HTTPConnection("127.0.0.1", self.server.origin,
                                              timeout=5)
        try:
            upstream.request("GET", self.path, headers={
                name: value for name, value in self.headers.items()
                if name.lower() != "connection"})
            reply = upstream.getresponse()
            body = reply.read()
            fields = reply.getheaders()
        finally:
            upstream.close()
        # Not send_response(), which would add a Date of its own.
        self.send_response_only(reply.status)
        for name, value in fields:
            if name.lower() == "date":
                value = altered_date(self.server.date, value)
            if value is not None and name.lower() != "connection":
                self.send_header(name, value)
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


@contextlib.contextmanager
def date_shim(origin, date):
    shim = http.server.ThreadingHTTPServer(("127.0.0.1", 0), DateShim)
    shim.daemon_threads = True
    shim.origin = int(origin.rsplit(":", 1)[1])
    shim.date = date
    threading.Thread(target=shim.serve_forever, daemon=True).start()
    try:
        yield f"http://127.0.0.1:{shim.server_address[1]}"
    finally:
        shim.shutdown()
        shim.server_close()


def player(number, url, start, stop, paced, seed):
    wait_until(start + random.Random(seed + number).random())
    last = None
    buffer = 0.0
    playing = False
    previous = CLOCK()
    events = []

    def advance(now):
        nonlocal buffer, previous
        elapsed = now - previous if playing else 0.0
        stall = max(0.0, elapsed - buffer)
        buffer = max(0.0, buffer - elapsed)
        previous = now
        return stall

    poll = 0
    failed = 0
    polls = []
    while CLOCK() < stop:
        sent = CLOCK()
        poll += 1
        request_id = f"{number}-{poll}"
        request = urllib.request.Request(url + "/live.m3u8",
                                         headers={"X-Player-Poll": request_id})
        try:
            with urllib.request.urlopen(request, timeout=5) as reply:
                names = [n for n in reply.read().decode().splitlines()
                         if n and not n.startswith("#")]
                status = reply.headers.get("X-Edge", "")
                age = reply.headers.get("Age-Ms", "")
        except OSError:
            # A reload that fails or times out is a result, so count it.
            failed += 1
            continue
        discovered = CLOCK()
        polls.append((status, age))
        if last is None:
            last = int(names[-3][:-3]) - 1
        fresh = [n for n in names if int(n[:-3]) > last]
        for name in fresh:
            seq = int(name[:-3])
            missed = seq - last - 1
            began = CLOCK()
            with urllib.request.urlopen(url + "/" + name, timeout=5) as reply:
                size = int(reply.headers["Content-Length"])
                received = 0
                while chunk := reply.read(4096):
                    received += len(chunk)
                    if paced:
                        wait_until(began + 0.75 * received / size)
                if received != size:
                    raise IOError("incomplete segment")
            done = CLOCK()
            stall = advance(done)
            if missed:
                buffer = 0.0
                playing = False
            before = buffer
            buffer += 1.0
            playing |= buffer >= 3
            events.append((number, seq, discovered, began, done, before, stall,
                           missed, status, age, request_id))
            last = seq
        wait_until(sent + (1.0 if fresh else 0.5))
    return events, failed, polls


def percentile(values, fraction):
    return sorted(values)[math.ceil(fraction * len(values)) - 1] if values else None


def run(args, media, out, policy, paced, loaded, rep, mixed=False, date=None):
    if (out / "summary.json").exists():
        # Keep completed runs so an interrupted benchmark can resume.
        return json.loads((out / "summary.json").read_text())
    shutil.rmtree(out, ignore_errors=True)
    out.mkdir()
    root = out / "media"
    root.mkdir()
    published = {i: publish(root, media, i) for i in range(6)}
    with contextlib.ExitStack() as stack:
        def launch(name, binary, config):
            return stack.enter_context(server(out / name, binary, config))

        def origin(name, header, extra=""):
            return launch(name, args.nginx, f"""
                root "{root}";
                location = /live.m3u8 {{ add_header Cache-Control "{header}"; {extra} }}
                location / {{ add_header Cache-Control "max-age=60"; }}
            """)

        legacy = origin("origin-a", POLICIES["second" if policy == "second" else "zero"])
        if mixed and policy == "second":
            fine = origin("origin-b", "max-age=1, max-age-ms=200",
                          "add_header Age 0; add_header Age-Ms 175;")
        else:
            fine = origin("origin-b", POLICIES[policy])
        origin_url = fine if mixed or policy in ("fine", "background") else legacy
        if date is not None:
            origin_url = stack.enter_context(date_shim(origin_url, date))

        def proxy(name, upstream, binary, mode):
            # Age-Ms is withheld unless enabled. The shield sends it to the
            # edge, and the edge to the players, which record it.
            option = (f"proxy_cache_fine_time {mode}; "
                      "proxy_cache_fine_age_header on;") if mode else ""
            return launch(name, binary, f"""
                location / {{
                    proxy_pass {upstream};
                    proxy_cache demo;
                    proxy_cache_lock on;
                    proxy_cache_background_update on;
                    {option}
                    add_header X-{name} $upstream_cache_status;
                }}
            """)
        shield = proxy("shield", origin_url, args.baseline if mixed else args.nginx,
                       None if mixed else "origin")
        if mixed:
            # The shield is explicitly outside the fine-age trust boundary.
            edge = launch("edge", args.nginx, f"""
                location / {{
                    proxy_pass {shield};
                    proxy_cache demo;
                    proxy_hide_header Age-Ms;
                    add_header X-edge $upstream_cache_status;
                }}
            """)
        else:
            edge = proxy("edge", shield, args.nginx, "trusted")
        start = CLOCK() + 0.2
        wall_start = time.time() + start - CLOCK()
        stop = start + args.warmup + args.seconds
        if loaded:
            log = stack.enter_context((out / "wrk.txt").open("w"))
            load = subprocess.Popen(["wrk", "-t2", "-c16", "--latency",
                                     f"-d{args.seconds + args.warmup}s",
                                     edge + "/live.m3u8"], stdout=log, stderr=log)
            def stop_load():
                if load.poll() is None:
                    load.terminate()
                load.wait()
            stack.callback(stop_load)
        with concurrent.futures.ThreadPoolExecutor(args.players) as pool:
            futures = [pool.submit(player, n, edge, start, stop, paced, rep * 100)
                       for n in range(args.players)]
            for i in range(args.seconds + args.warmup):
                wait_until(start + i)
                published[i + 6] = publish(root, media, i + 6)
            results = [future.result() for future in futures]
            events = [event for found, _, _ in results for event in found]
            failed = sum(count for _, count, _ in results)
            polls = [poll for _, _, seen in results for poll in seen]
        if loaded and load.wait(timeout=10):
            raise RuntimeError("wrk failed; see wrk.txt")

    fields = "player seq published discovered fetch_start complete buffer_s stall_s missed edge age_ms poll_id"
    with (out / "events.csv").open("w") as f:
        writer = csv.writer(f)
        writer.writerow(fields.split())
        writer.writerows((n, seq, published[seq], *rest) for n, seq, *rest in events)
    selected = [e for e in events if start + args.warmup <= e[2] < stop]
    discovery = [(e[2] - published[e[1]]) * 1000 for e in selected]
    completion = [(e[4] - published[e[1]]) * 1000 for e in selected]
    window = (wall_start + args.warmup, wall_start + args.warmup + args.seconds)
    origin_gets = 0
    for path in out.glob("origin-*/logs/access.log"):
        for line in path.read_text().splitlines():
            stamp, uri, *_ = line.split()
            origin_gets += uri == "/live.m3u8" and window[0] <= float(stamp) < window[1]
    if not selected:
        raise RuntimeError("no measured segment discoveries")
    if mixed and any(e[9] or (policy == "fine" and e[8] == "HIT") for e in selected):
        raise AssertionError("mixed path violated its whole-second fallback")
    # Allow a full target duration for discovery before the measurement ends.
    cohort = {seq for seq, stamp in published.items()
              if start + args.warmup <= stamp < stop - 1.0}
    before_end = {(e[0], e[1]) for e in events if e[1] in cohort and e[2] < stop}
    stats = dict(policy=policy, paced=paced, load=loaded, rep=rep, mixed=mixed,
                 discoveries=len(selected), discovery_p50_ms=percentile(discovery, .5),
                 discovery_p95_ms=percentile(discovery, .95),
                 completion_p95_ms=percentile(completion, .95),
                 buffer_p05_s=percentile([e[5] for e in selected], .05),
                 stalled_player_seconds=sum(e[6] for e in selected),
                 undiscovered_player_segments=args.players * len(cohort) - len(before_end),
                 late_downloads=sum(e[6] > 0 for e in selected),
                 missed=sum(e[7] for e in selected),
                 failed_playlist_requests=failed,
                 origin_playlist_gets_per_segment=origin_gets / args.seconds,
                 playlist_reloads=len(polls),
                 edge_hit_ratio=sum(s == "HIT" for s, _ in polls) / len(polls),
                 age_ms_max=max((int(a) for _, a in polls if a), default=None),
                 age_ms_missing=sum(not a for _, a in polls))
    if loaded:
        report = (out / "wrk.txt").read_text()
        rate = re.search(r"Requests/sec:\s+([\d.]+)", report)
        if rate is None:
            raise RuntimeError("missing wrk request rate")
        stats["wrk_requests_per_second"] = float(rate.group(1))
        stats["wrk_errors"] = [line.strip() for line in report.splitlines()
                               if "errors:" in line or "Non-2xx" in line]
    events_in_order = sorted(selected, key=lambda e: e[2])
    sample = events_in_order[len(events_in_order) // 2]
    stats["sample"] = dict(player=sample[0], segment=sample[1],
                           published=published[sample[1]], discovered=sample[2],
                           fetch_start=sample[3], complete=sample[4],
                           edge=sample[8], age_ms=sample[9], poll_id=sample[10])
    (out / "summary.json").write_text(json.dumps(stats, indent=2))
    print(json.dumps(stats), flush=True)
    return stats


def check_dates(args, media, root):
    """Run every row of DATE_ROWS; return the number that failed."""
    failures = 0
    for number, row in enumerate(DATE_ROWS):
        stats = run(args, media, root / f"dates-{number}", row["policy"],
                    False, False, 0, date=row["date"])
        expected = row["expected"]
        wrong = []
        if stats["failed_playlist_requests"]:
            wrong.append(f"{stats['failed_playlist_requests']} reloads failed")
        if stats["edge_hit_ratio"] < expected.get("hit_ratio_min", 0):
            wrong.append(f"hit ratio {stats['edge_hit_ratio']:.2f}")
        if stats["edge_hit_ratio"] > expected.get("hit_ratio_max", 1):
            wrong.append(f"hit ratio {stats['edge_hit_ratio']:.2f}")
        if "age_ms_max" in expected:
            if stats["age_ms_missing"]:
                wrong.append(f"{stats['age_ms_missing']} reloads without Age-Ms")
            elif stats["age_ms_max"] > expected["age_ms_max"]:
                wrong.append(f"Age-Ms {stats['age_ms_max']}")
        if stats["discovery_p95_ms"] > expected["discovery_p95_max_ms"]:
            wrong.append(f"discovery p95 {stats['discovery_p95_ms']:.0f} ms")
        failures += bool(wrong)
        print(f"{'FAIL' if wrong else 'ok'} - {row['kind']}: {row['description']}"
              f" (expected {expected}; hit ratio {stats['edge_hit_ratio']:.2f},"
              f" largest Age-Ms {stats['age_ms_max']}, discovery p95"
              f" {stats['discovery_p95_ms']:.0f} ms)"
              + (": " + ", ".join(wrong) if wrong else ""), flush=True)
    print(f"{len(DATE_ROWS) - failures} of {len(DATE_ROWS)} rows passed")
    return failures


def compare(root):
    groups = {}
    for summary in sorted(root.glob("*/summary.json")):
        run_stats = json.loads(summary.read_text())
        key = tuple(run_stats[k] for k in ("policy", "paced", "load", "mixed"))
        groups.setdefault(key, []).append(run_stats)
    metrics = ("discovery_p50_ms", "discovery_p95_ms", "completion_p95_ms",
               "buffer_p05_s", "stalled_player_seconds", "late_downloads",
               "undiscovered_player_segments", "failed_playlist_requests",
               "origin_playlist_gets_per_segment")
    # Preserve paired per-run observations in the original summaries.
    with (root / "comparison.csv").open("w") as stream:
        writer = csv.writer(stream)
        writer.writerow(("policy", "paced", "load", "mixed", "repetitions", *metrics))
        for key, repetitions in sorted(groups.items()):
            writer.writerow((*key, len(repetitions),
                             *(statistics.median(r.get(m, 0) for r in repetitions)
                               for m in metrics)))
    print(f"Comparison (median of per-run metrics): {root / 'comparison.csv'}")


def main():
    p = argparse.ArgumentParser()
    p.add_argument("mode", choices=["demo", "bench", "dates"])
    p.add_argument("--nginx", required=True)
    p.add_argument("--baseline", help="unmodified nginx; not used by dates")
    p.add_argument("--output", type=Path)
    p.add_argument("--seconds", type=int)
    p.add_argument("--players", type=int, default=20)
    args = p.parse_args()
    bench = args.mode == "bench"
    if args.seconds is None:
        args.seconds = 60 if bench else 6
    args.warmup = 10 if bench else 2
    if args.seconds < 1 or args.players < 1:
        p.error("seconds and players must be positive")
    if args.mode != "dates" and not args.baseline:
        p.error("--baseline is required")
    root = (args.output or Path(tempfile.mkdtemp(prefix="nginx-hls-"))).resolve()
    root.mkdir(exist_ok=True)
    print(f"Results: {root}", flush=True)
    media = root / "encoded"
    if not media.exists():
        media.mkdir()
        encode(media, 6 + args.seconds + args.warmup)
    if args.mode == "dates":
        sys.exit(1 if check_dates(args, media, root) else 0)
    for rep in range(3 if bench else 1):
        for paced in ([False, True] if bench else [False]):
            for loaded in ([False, True] if bench else [False]):
                for policy in POLICIES:
                    run(args, media, root / f"{policy}-{rep}-{int(paced)}-{int(loaded)}",
                        policy, paced, loaded, rep)
    for policy in ("fine", "second"):
        run(args, media, root / f"mixed-{policy}", policy, False, False, 0,
            mixed=True)
    compare(root)


if __name__ == "__main__":
    main()
