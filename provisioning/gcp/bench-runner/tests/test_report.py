"""Unit tests for provisioning/gcp/bench-runner/report.py."""

import contextlib
import io
import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import report  # noqa: E402


class ReportTest(unittest.TestCase):
    def _write_run(self, root: Path, *, disk_json=None, ebs_json=None, extra_iops=100):
        (root / "bench.log").write_text(
            'time=2026-10-30T10:00:00Z level=INFO msg="phase: initialize"\n'
            'time=2026-10-30T10:00:05Z level=INFO msg="phase: load"\n'
            'time=2026-10-30T10:00:15Z level=INFO msg="phase: final check"\n'
        )
        t0 = int(report.to_ms("2026-10-30T10:00:05Z"))
        t1 = int(report.to_ms("2026-10-30T10:00:10Z"))
        t2 = int(report.to_ms("2026-10-30T10:00:15Z"))

        # Bench stats
        (root / "stats.tsv").write_text(
            f"H ts={t0} hz=100 ncpu=4 page=4096 quota=4.000 host=bench\n"
            f"S ts={t0} cpu=100,0,50,850,0,0,0,0 mem=8388608,6291456,0,0 tcp=10,0 net.eth0=1000,1000\n"
            f"S ts={t1} cpu=250,0,100,1650,0,0,0,0 mem=8388608,6000000,0,0 tcp=25,0 net.eth0=1001000,501000\n"
            f"S ts={t2} cpu=400,0,150,2450,0,0,0,0 mem=8388608,5800000,0,0 tcp=30,0 net.eth0=2001000,1001000\n"
            f"P ts={t0} pid=1 comm=isureal-bench ticks=100 rss=1000\n"
            f"P ts={t2} pid=1 comm=isureal-bench ticks=500 rss=2000\n"
        )

        # db1 host stats with disk IOPS & PSI
        db1 = root / "hosts" / "db1"
        db1.mkdir(parents=True)
        # 5s interval -> extra_iops * 5 read ops, 50 MB/s -> 50e6 * 5 / 512 sectors
        r_ops_1 = extra_iops * 5
        r_ops_2 = extra_iops * 10
        w_sec_1 = int(20 * 1e6 * 5 / 512)
        w_sec_2 = int(20 * 1e6 * 10 / 512)
        (db1 / "stats.tsv").write_text(
            f"H ts={t0} hz=100 ncpu=2 page=4096 quota=none host=team1-db1\n"
            f"D name=nvme0n1 serial=persistent-disk-0\n"
            f"S ts={t0} cpu=100,0,20,880,0,0,0,0 mem=4194304,2097152,1024,0 tcp=15,0 "
            f"net.ens4=100,100 disk.nvme0n1=0,0,0,0,0,0,0,0,0 psi.io.full=0 psi.memory.some=0\n"
            f"S ts={t1} cpu=200,0,40,1760,0,0,0,0 mem=4194304,2000000,2048,0 tcp=20,0 "
            f"net.ens4=500100,200100 disk.nvme0n1={r_ops_1},10000,{r_ops_1},100,{w_sec_1},200,0,1000,1500 "
            f"psi.io.full=100000 psi.memory.some=0\n"
            f"S ts={t2} cpu=300,0,60,2640,0,0,0,0 mem=4194304,1900000,4096,0 tcp=22,0 "
            f"net.ens4=1000100,400100 disk.nvme0n1={r_ops_2},20000,{r_ops_2},200,{w_sec_2},400,0,2000,3000 "
            f"psi.io.full=200000 psi.memory.some=0\n"
            f"P ts={t0} pid=42 comm=postgres ticks=50 rss=5000\n"
            f"P ts={t2} pid=42 comm=postgres ticks=250 rss=6000\n"
        )
        if disk_json is not None:
            (db1 / "disk.json").write_text(json.dumps(disk_json))
        if ebs_json is not None:
            (db1 / "ebs.json").write_text(json.dumps(ebs_json))

        # result.json with scores
        (root / "result.json").write_text(
            json.dumps(
                {
                    "pass": True,
                    "score": 1234,
                    "scores": [
                        {"region": "asia", "day": 1, "tag": "post", "points": 500},
                        {"region": "europe", "day": 1, "tag": "post", "points": 400},
                        {"region": "america", "day": 1, "tag": "gate", "points": 334},
                    ],
                }
            )
        )

    def test_gcp_hyperdisk_limits_and_saturation_flag(self):
        with tempfile.TemporaryDirectory() as d:
            run = Path(d)
            self._write_run(
                run,
                disk_json={
                    "machineType": "c4-highcpu-2",
                    "disks": [
                        {
                            "name": "team1-db1",
                            "deviceName": "persistent-disk-0",
                            "type": "hyperdisk-balanced",
                            "sizeGb": 60,
                            "provisionedIops": 6000,
                            "provisionedThroughput": 200,
                        }
                    ],
                },
                extra_iops=5600,
            )
            buf = io.StringIO()
            with contextlib.redirect_stdout(buf):
                report.main([str(run)])
            output = buf.getvalue()
            self.assertIn("limit: hyperdisk-balanced 6000 IOPS 200 MB/s (60 GB, c4-highcpu-2)", output)
            self.assertIn("! db1 nvme0n1: near the disk IOPS limit", output)
            self.assertIn("score by day and region", output)
            self.assertTrue((run / "timeline.csv").exists())

    def test_legacy_ebs_json_backwards_compatibility(self):
        with tempfile.TemporaryDirectory() as d:
            run = Path(d)
            self._write_run(
                run,
                ebs_json={
                    "instanceType": "c6in.large",
                    "instanceLimits": {
                        "BaselineIops": 3000,
                        "BaselineThroughputInMBps": 125,
                        "MaximumIops": 12000,
                        "MaximumThroughputInMBps": 1250,
                    },
                    "volumes": [
                        {
                            "id": "vol-0123456789abcdef0",
                            "type": "gp3",
                            "size": 60,
                            "iops": 6000,
                            "throughput": 200,
                        }
                    ],
                },
                extra_iops=100,
            )
            buf = io.StringIO()
            with contextlib.redirect_stdout(buf):
                report.main([str(run)])
            output = buf.getvalue()
            self.assertIn("limit: gp3 6000 IOPS 200 MiB/s; c6in.large baseline 3000 IOPS", output)
            self.assertIn("no saturated host found", output)

    def test_router_qdisc_and_haproxy_deltas(self):
        with tempfile.TemporaryDirectory() as d:
            run = Path(d)
            self._write_run(run)
            router = run / "hosts" / "router"
            router.mkdir(parents=True)
            (router / "tc-start.txt").write_text(
                "qdisc htb 1: dev data0 root refcnt 2 r2q 10\n"
                " Sent 1000000 bytes 100 pkt (dropped 0, overlimits 0 requeues 0)\n"
            )
            (router / "tc-end.txt").write_text(
                "qdisc htb 1: dev data0 root refcnt 2 r2q 10\n"
                " Sent 6000000 bytes 600 pkt (dropped 12, overlimits 5 requeues 0)\n"
            )
            (router / "haproxy-start.txt").write_text("frontend.http.hrsp_5xx: 1\n")
            (router / "haproxy-end.txt").write_text("frontend.http.hrsp_5xx: 4\n")

            buf = io.StringIO()
            with contextlib.redirect_stdout(buf):
                report.main([str(run)])
            output = buf.getvalue()
            self.assertIn("router qdisc (whole run):", output)
            self.assertIn("data0", output)
            self.assertIn("! router: 12 packets dropped by qdisc on data0", output)
            self.assertIn("frontend.http.hrsp_5xx: +3", output)


if __name__ == "__main__":
    unittest.main()
