#!/usr/bin/env python3
import json
import os
import sys
import tempfile
import unittest
from collections import Counter
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))

import watch  # noqa: E402


def worker(wid, status="queued", **kw):
    base = {
        "id": wid,
        "model": "opencode-go/muse-ember-1.1-free",
        "status": status,
        "started_at": None,
        "finished_at": None,
        "last_line": "",
    }
    base.update(kw)
    return base


def state(workers, **kw):
    base = {
        "run_id": "20261213-163102-a1b2",
        "model": "opencode-go/muse-ember-1.1-free",
        "started_at": 1000.0,
        "finished_at": None,
        "log_dir": "/tmp/swarm_logs/run",
        "workers": {w["id"]: w for w in workers},
    }
    base.update(kw)
    return base


class WidthTruncateTests(unittest.TestCase):
    def test_strips_ansi(self):
        self.assertEqual(watch.strip_ansi("\x1b[36mhi\x1b[0m"), "hi")
        self.assertEqual(watch.display_width("\x1b[36mhi\x1b[0m"), 2)

    def test_wide_and_combining_chars(self):
        self.assertEqual(watch.display_width("你好"), 4)          # CJK = 2 each
        self.assertEqual(watch.display_width("é"), 1)       # combining accent
        self.assertEqual(watch.display_width("a\tb"), 2)          # controls ignored

    def test_truncate_respects_width(self):
        for text, width in [("hello world", 5), ("你好世界你好", 5), ("short", 10), ("x", 1), ("abc", 0)]:
            out = watch.truncate(text, width)
            self.assertLessEqual(watch.display_width(out), max(0, width))
        self.assertEqual(watch.truncate("hello world", 5), "hell…")
        self.assertEqual(watch.truncate("你好世界", 5), "你好…")
        self.assertEqual(watch.truncate("short", 10), "short")

    def test_truncate_strips_ansi_and_newlines(self):
        out = watch.truncate("\x1b[31mboom\nnext\x1b[0m", 20)
        self.assertNotIn("\x1b", out)
        self.assertNotIn("\n", out)

    def test_fit_pads_to_width(self):
        self.assertEqual(watch.display_width(watch.fit("hi", 5)), 5)
        self.assertEqual(watch.display_width(watch.fit("hello!", 5, align="right")), 5)


class LayoutTests(unittest.TestCase):
    def test_tiers(self):
        full = watch.layout_for(120)
        self.assertTrue(full.show_model)
        self.assertTrue(full.show_time)
        mid = watch.layout_for(80)
        self.assertFalse(mid.show_model)
        self.assertTrue(mid.show_time)
        small = watch.layout_for(60)
        self.assertFalse(small.show_model)
        self.assertFalse(small.show_time)

    def test_activity_always_gets_room(self):
        for width in (30, 40, 50, 69, 70, 99, 100, 160):
            self.assertGreaterEqual(watch.layout_for(width).activity_w, 5, width)

    def test_rows_fit_never_exceed_terminal(self):
        workers = [
            worker("decode-tests", "ok", started_at=1000.0, finished_at=1084.2,
                   last_line="cargo test -p decode passed"),
            worker("very-long-worker-id-that-overflows", "running", started_at=1040.0,
                   last_line="你好世界 processing a very long activity line that keeps going"),
            worker("queued-one", "queued"),
        ]
        for cols in (24, 40, 60, 80, 100, 120):
            for rows in (3, 8, 24):
                frame = watch.build_frame(state(workers), tick=1, cols=cols, rows=rows,
                                          use_color=False, now=1100.0)
                self.assertLessEqual(len(frame), rows, (cols, rows))
                for line in frame:
                    self.assertLessEqual(watch.display_width(line), cols, (cols, rows, line))

    def test_model_column_dropped_when_narrow(self):
        workers = [worker("a-worker", "ok", last_line="done")]
        frame = watch.build_frame(state(workers), cols=80, rows=24, use_color=False, now=1001.0)
        self.assertNotIn("MODEL", "\n".join(frame))
        frame = watch.build_frame(state(workers), cols=120, rows=24, use_color=False, now=1001.0)
        self.assertIn("MODEL", "\n".join(frame))


class SummaryProgressTests(unittest.TestCase):
    def test_fmt_duration_unified(self):
        self.assertEqual(watch.fmt_duration(0), "0.0s")
        self.assertEqual(watch.fmt_duration(42.5), "42.5s")
        self.assertEqual(watch.fmt_duration(84.2), "1m24.2s")
        self.assertEqual(watch.fmt_duration(62.3), "1m02.3s")
        self.assertEqual(watch.fmt_duration(3723.4), "1h02m03.4s")
        self.assertEqual(watch.fmt_duration(-5), "0.0s")

    def test_status_summary(self):
        counts = Counter({"ok": 2, "running": 1, "queued": 1})
        s = watch.status_summary(counts)
        self.assertIn("2 ok", s)
        self.assertIn("1 running", s)
        self.assertIn("1 queued", s)
        self.assertEqual(watch.status_summary([]), "no workers")
        workers = [worker("a", "error")]
        self.assertIn("1 error", watch.status_summary(workers))

    def test_progress_bar(self):
        self.assertEqual(watch.progress_bar(1, 2, 10), "█████░░░░░")
        self.assertEqual(watch.progress_bar(0, 4, 4), "░░░░")
        self.assertEqual(watch.progress_bar(4, 4, 4), "████")
        self.assertEqual(watch.progress_bar(1, 2, 4, ascii_only=True), "##--")
        self.assertEqual(watch.progress_bar(0, 0, 3), "░░░")
        self.assertEqual(watch.progress_bar(1, 2, 0), "")

    def test_header_shows_progress_and_elapsed(self):
        workers = [worker("a", "ok", started_at=1000.0, finished_at=1010.0),
                   worker("b", "running", started_at=1000.0)]
        frame = watch.build_frame(state(workers), cols=120, rows=24, use_color=False, now=1030.0)
        joined = "\n".join(frame)
        self.assertIn("1/2", joined)
        self.assertIn("50%", joined)
        self.assertIn("Elapsed:", joined)


class OrderingOverflowTests(unittest.TestCase):
    def test_running_first_stable(self):
        workers = [worker("q1"), worker("r1", "running"), worker("ok1", "ok"), worker("r2", "running")]
        ordered = [w["id"] for w in watch.ordered_workers(workers)]
        self.assertEqual(ordered, ["r1", "r2", "q1", "ok1"])

    def test_visible_workers_windows(self):
        workers = [worker(f"w{i}", "ok") for i in range(5)]
        shown, hidden = watch.visible_workers(workers, 3)
        self.assertEqual(len(shown), 3)
        self.assertEqual(hidden, 2)
        shown, hidden = watch.visible_workers(workers, 10)
        self.assertEqual((len(shown), hidden), (5, 0))

    def test_overflow_line_and_running_visible(self):
        workers = [worker(f"w{i}", "queued") for i in range(10)]
        workers.append(worker("hot", "running", started_at=1000.0, last_line="working"))
        frame = watch.build_frame(state(workers), cols=120, rows=12, use_color=False, now=1005.0)
        joined = "\n".join(frame)
        self.assertIn("hot", joined)          # running worker survives windowing
        self.assertIn("+", joined)
        self.assertIn("more", joined)
        self.assertLessEqual(len(frame), 12)

    def test_frame_height_invariant_many_workers(self):
        workers = [worker(f"worker-{i}", "running" if i == 0 else "queued") for i in range(40)]
        for rows in (8, 10, 24):
            frame = watch.build_frame(state(workers), cols=100, rows=rows, use_color=False, now=1001.0)
            self.assertLessEqual(len(frame), rows)


class StateShapeTests(unittest.TestCase):
    def test_workers_as_list(self):
        st = state([])
        st["workers"] = [worker("a", "ok"), worker("b", "queued")]
        self.assertEqual([w["id"] for w in watch.normalize_workers(st)], ["a", "b"])
        frame = watch.build_frame(st, cols=120, rows=24, use_color=False, now=1001.0)
        self.assertIn("a", "\n".join(frame))

    def test_finished_freezes_spinner(self):
        workers = [worker("a", "ok", started_at=1000.0, finished_at=1010.0)]
        st = state(workers, finished_at=1010.0)
        frame = watch.build_frame(st, tick=3, cols=120, rows=24, use_color=False, now=2000.0)
        joined = "\n".join(frame)
        self.assertIn("finished in 10.0s", joined)
        self.assertTrue(watch.is_finished(st, watch.normalize_workers(st)))

    def test_waiting_frame(self):
        frame = watch.build_frame(None, tick=0, cols=80, rows=24, use_color=False)
        self.assertIn("waiting for swarm run", "\n".join(frame))
        self.assertLessEqual(len(frame), 24)

    def test_stale_badge(self):
        workers = [worker("a", "running", started_at=1000.0)]
        frame = watch.build_frame(state(workers), cols=120, rows=24, use_color=False,
                                  stale_seconds=12.0, now=1012.0)
        self.assertIn("stale 12.0s", "\n".join(frame))

    def test_ascii_frame_has_no_unicode_fills(self):
        workers = [worker("a", "running", started_at=1000.0, last_line="go")]
        frame = watch.build_frame(state(workers), cols=120, rows=24,
                                  use_color=False, ascii_only=True, now=1001.0)
        joined = "\n".join(frame)
        self.assertNotIn("─", joined)
        self.assertNotIn("█", joined)
        self.assertIn("-", joined)

    def test_color_frame_still_fits(self):
        workers = [worker("a", "running", started_at=1000.0, last_line="go")]
        frame = watch.build_frame(state(workers), cols=60, rows=24, use_color=True, now=1001.0)
        for line in frame:
            self.assertLessEqual(watch.display_width(line), 60)


class SchemaV2Tests(unittest.TestCase):
    def test_fmt_compact_duration(self):
        self.assertEqual(watch.fmt_compact_duration(42.0), "42.0s")
        self.assertEqual(watch.fmt_compact_duration(84.2), "1m24s")
        self.assertEqual(watch.fmt_compact_duration(300), "5m")
        self.assertEqual(watch.fmt_compact_duration(3720), "1h02m")

    def test_fmt_token_count(self):
        self.assertEqual(watch.fmt_token_count(0), "0")
        self.assertEqual(watch.fmt_token_count(999), "999")
        self.assertEqual(watch.fmt_token_count(18200), "18.2k")
        self.assertEqual(watch.fmt_token_count(1000), "1k")
        self.assertEqual(watch.fmt_token_count(1_500_000), "1.5M")

    def test_time_cell_running_with_timeout(self):
        w = worker("a", "running", started_at=1000.0, timeout=300)
        text, frac = watch.time_cell(w, now=1042.0)
        self.assertEqual(text, "42.0s/5m")
        self.assertAlmostEqual(frac, 42.0 / 300)

    def test_time_cell_running_idle_timeout(self):
        w = worker("a", "running", started_at=1000.0, last_event_at=1030.0,
                   timeout=300)
        text, frac = watch.time_cell(w, now=1042.0)
        self.assertEqual(text, "42.0s idle 12.0s")
        self.assertAlmostEqual(frac, 12.0 / 300)

    def test_time_cell_running_idle_no_timeout(self):
        w = worker("a", "running", started_at=1000.0, last_event_at=1030.0,
                   timeout=0)
        text, frac = watch.time_cell(w, now=1042.0)
        self.assertEqual(text, "42.0s")
        self.assertIsNone(frac)

    def test_time_cell_finished_and_no_timeout(self):
        w = worker("a", "ok", started_at=1000.0, finished_at=1010.0, timeout=300)
        text, frac = watch.time_cell(w, now=2000.0)
        self.assertEqual(text, "10.0s")
        self.assertIsNone(frac)
        w2 = worker("b", "running", started_at=1000.0)
        text2, frac2 = watch.time_cell(w2, now=1010.0)
        self.assertEqual(text2, "10.0s")
        self.assertIsNone(frac2)
        self.assertEqual(watch.time_cell(worker("c", "queued"), now=1010.0), ("-", None))

    def test_time_cell_color_thresholds(self):
        def frame_at(elapsed):
            w = worker("a", "running", started_at=1000.0, timeout=100)
            return "\n".join(watch.build_frame(state([w]), cols=120, rows=24,
                                               use_color=True, now=1000.0 + elapsed))
        self.assertIn(watch.COLORS["warning"], frame_at(85.0))    # >=80%
        self.assertIn(watch.COLORS["error"], frame_at(97.0))      # >=95%
        plain = "\n".join(watch.build_frame(
            state([worker("a", "running", started_at=1000.0, timeout=100)]),
            cols=120, rows=24, use_color=True, now=1010.0))
        self.assertNotIn(watch.COLORS["warning"], plain)

    def test_time_column_width_is_10(self):
        layout = watch.layout_for(120)
        self.assertEqual(layout.time_w, 10)
        self.assertEqual(watch.layout_for(80).time_w, 10)

    def test_worktree_and_attempt_badges(self):
        w = worker("wt-worker", "running", started_at=1000.0, worktree=True, attempt=2)
        self.assertEqual(watch.worker_display_id(w), "⎇ wt-worker#2")
        self.assertEqual(watch.worker_display_id(w, ascii_only=True), "@ wt-worker#2")
        frame = watch.build_frame(state([w]), cols=120, rows=24, use_color=False, now=1001.0)
        self.assertIn("⎇ wt-worker#2", "\n".join(frame))
        plain = worker("plain", "queued")
        self.assertEqual(watch.worker_display_id(plain), "plain")

    def test_token_aggregate_in_summary(self):
        workers = [
            worker("a", "ok", started_at=1000.0, finished_at=1010.0, steps=40,
                   tokens={"input": 10000, "output": 8000, "reasoning": 200,
                            "cache_read": 99999, "cache_write": 0}),
            worker("b", "running", started_at=1000.0, steps=24,
                   tokens={"input": 0, "output": 0, "reasoning": 0,
                            "cache_read": 0, "cache_write": 0}),
        ]
        frame = watch.build_frame(state(workers), cols=160, rows=24, use_color=False, now=1020.0)
        joined = "\n".join(frame)
        self.assertIn("18.2k tok", joined)   # cache tokens excluded
        self.assertIn("64 steps", joined)

    def test_legacy_state_unchanged_no_aggregate(self):
        workers = [worker("a", "running", started_at=1000.0, last_line="go")]
        frame = watch.build_frame(state(workers), cols=160, rows=24, use_color=False, now=1010.0)
        joined = "\n".join(frame)
        self.assertNotIn("tok", joined)
        self.assertNotIn("steps", joined)
        self.assertEqual(watch.token_totals(workers), (0, 0, False))

    def test_v2_frame_invariants_at_all_sizes(self):
        workers = [
            worker("⎇ very-long-worktree-worker-id", "running", started_at=1000.0, timeout=300,
                   worktree=True, attempt=3, steps=12,
                   tokens={"input": 5000, "output": 100, "reasoning": 0,
                            "cache_read": 0, "cache_write": 0},
                   last_line="working on a long activity line 里"),
            worker("b", "queued", timeout=60),
        ]
        for cols in (40, 60, 80, 100, 140):
            frame = watch.build_frame(state(workers), cols=cols, rows=24, use_color=True, now=1100.0)
            self.assertLessEqual(len(frame), 24)
            for line in frame:
                self.assertLessEqual(watch.display_width(line), cols, (cols, line))


class DiscoverStateFileTests(unittest.TestCase):
    def _write(self, directory, name, workers, started_at, finished_at=None):
        p = Path(directory) / name
        p.write_text(json.dumps(
            state(workers, started_at=started_at, finished_at=finished_at)))
        return p

    def test_picks_latest_unfinished_over_finished_default(self):
        with tempfile.TemporaryDirectory() as d:
            self._write(d, "swarm_status.json", [worker("a", "ok")],
                        1000.0, finished_at=1100.0)
            self._write(d, "swarm_m2_status.json", [worker("b", "running")], 2000.0)
            m3 = self._write(d, "swarm_m3_status.json", [worker("c", "running")], 3000.0)
            default = Path(d) / "swarm_status.json"
            self.assertEqual(watch.discover_state_file(default), m3)

    def test_falls_back_to_default_when_all_finished(self):
        with tempfile.TemporaryDirectory() as d:
            self._write(d, "swarm_status.json", [worker("a", "ok")],
                        1000.0, finished_at=1100.0)
            self._write(d, "swarm_m2_status.json", [worker("b", "timeout")], 2000.0)
            default = Path(d) / "swarm_status.json"
            self.assertEqual(watch.discover_state_file(default), default)

    def test_default_used_when_no_candidates(self):
        with tempfile.TemporaryDirectory() as d:
            default = Path(d) / "swarm_status.json"
            self.assertEqual(watch.discover_state_file(default), default)

    def test_footer_names_state_file(self):
        frame = watch.build_frame(state([worker("a", "running", started_at=1000.0)]),
                                  cols=160, rows=24, use_color=False, now=1001.0,
                                  state_file="/tmp/swarm_m3_status.json")
        self.assertIn("state: /tmp/swarm_m3_status.json", "\n".join(frame))

    def test_discovers_both_prefix_and_suffix_status_names(self):
        with tempfile.TemporaryDirectory() as d:
            self._write(d, "swarm_status.json", [worker("a", "ok")],
                        1000.0, finished_at=1100.0)
            suffix = self._write(d, "swarm_m3_status.json",
                                 [worker("b", "running")], 2000.0)
            prefix = self._write(d, "swarm_status_review.json",
                                 [worker("c", "running")], 3000.0)
            default = Path(d) / "swarm_status.json"
            self.assertEqual(watch.live_state_candidates(default),
                             [prefix, suffix])
            self.assertEqual(watch.discover_state_file(default), prefix)

    def test_live_candidates_excludes_finished(self):
        with tempfile.TemporaryDirectory() as d:
            self._write(d, "swarm_status_old.json", [worker("a", "ok")],
                        1000.0, finished_at=1100.0)
            live = self._write(d, "swarm_status_live.json",
                               [worker("b", "running")], 2000.0)
            default = Path(d) / "swarm_status.json"
            self.assertEqual(watch.live_state_candidates(default), [live])

    def test_search_dirs_include_tmpdir_opencode_for_default(self):
        with tempfile.TemporaryDirectory() as tmp:
            opencode = Path(tmp) / "opencode"
            opencode.mkdir()
            old = os.environ.get("TMPDIR")
            os.environ["TMPDIR"] = tmp
            try:
                dirs = watch.state_search_dirs(Path("/tmp/swarm_status.json"))
            finally:
                if old is None:
                    os.environ.pop("TMPDIR", None)
                else:
                    os.environ["TMPDIR"] = old
            self.assertIn(Path("/tmp"), dirs)
            self.assertIn(opencode, dirs)

    def test_live_candidates_scans_all_search_dirs(self):
        with tempfile.TemporaryDirectory() as d1, \
                tempfile.TemporaryDirectory() as d2:
            self._write(d1, "swarm_status.json", [worker("a", "ok")],
                        1000.0, finished_at=1100.0)
            new = self._write(d2, "swarm_status.json",
                              [worker("b", "running")], 3000.0)
            default = Path(d1) / "swarm_status.json"
            self.assertEqual(
                watch.live_state_candidates(default, [Path(d1), Path(d2)]),
                [new],
            )
            # Custom/default-path dirs are not polluted by TMPDIR's opencode dir.
            self.assertEqual(watch.live_state_candidates(default), [])

    def test_live_candidates_include_registry_and_dedupe_runs(self):
        with tempfile.TemporaryDirectory() as legacy, \
                tempfile.TemporaryDirectory() as registry:
            shared = self._write(legacy, "swarm_status.json",
                                 [worker("a", "running")], 2000.0)
            shutil_copy = Path(registry) / "shared-run.json"
            shutil_copy.write_text(shared.read_text())
            new = Path(registry) / "new-run.json"
            new.write_text(json.dumps(state(
                [worker("b", "running")], run_id="new-run", started_at=3000.0)))
            default = Path(legacy) / "swarm_status.json"
            self.assertEqual(
                watch.live_state_candidates(
                    default, [Path(legacy)], [Path(registry)]
                ),
                [new, shared],
            )


class MultiRunFrameTests(unittest.TestCase):
    def test_single_run_delegates_to_build_frame(self):
        st = state([worker("a", "running", started_at=1000.0, last_line="go")])
        run = {"state": st, "state_file": "/tmp/swarm_status.json",
               "stale_seconds": None}
        self.assertEqual(
            watch.build_multi_frame([run], tick=2, cols=100, rows=20,
                                    use_color=False, now=1010.0),
            watch.build_frame(st, tick=2, cols=100, rows=20, use_color=False,
                              now=1010.0, state_file="/tmp/swarm_status.json"),
        )

    def test_multi_frame_shows_all_runs_and_fits(self):
        runs = [
            {"state": state([worker("alpha-worker", "running", started_at=1000.0,
                                    last_line="working")],
                            run_id="run-one", started_at=1000.0),
             "state_file": "/tmp/swarm_status_review.json",
             "stale_seconds": 12.0},
            {"state": state([worker("beta-worker", "ok", started_at=1000.0,
                                    finished_at=1005.0)],
                            run_id="run-two", started_at=2000.0,
                            finished_at=2010.0),
             "state_file": "/tmp/swarm_m2_status.json",
             "stale_seconds": None},
        ]
        frame = watch.build_multi_frame(runs, tick=1, cols=120, rows=24,
                                        use_color=False, now=1012.0)
        joined = "\n".join(frame)
        self.assertIn("2 runs", joined)
        self.assertIn("run-one", joined)
        self.assertIn("run-two", joined)
        self.assertIn("alpha-worker", joined)
        self.assertIn("beta-worker", joined)
        self.assertIn("state: /tmp/swarm_status_review.json", joined)
        self.assertIn("state: /tmp/swarm_m2_status.json", joined)
        self.assertIn("stale 12.0s", joined)

        for cols in (40, 60, 80, 100, 140):
            for rows in (6, 8, 12, 24):
                for use_color in (False, True):
                    frame = watch.build_multi_frame(
                        runs, tick=1, cols=cols, rows=rows,
                        use_color=use_color, now=1012.0,
                    )
                    self.assertLessEqual(len(frame), rows, (cols, rows))
                    for line in frame:
                        self.assertLessEqual(
                            watch.display_width(line), cols, (cols, rows, line)
                        )

    def test_multi_frame_ascii_and_many_runs(self):
        runs = []
        for i in range(4):
            runs.append({
                "state": state([worker(f"w{i}", "running", started_at=1000.0)],
                               run_id=f"run-{i}", started_at=1000.0 + i),
                "state_file": f"/tmp/swarm_status_{i}.json",
                "stale_seconds": None,
            })
        frame = watch.build_multi_frame(runs, tick=0, cols=80, rows=8,
                                        use_color=False, ascii_only=True,
                                        now=1010.0)
        joined = "\n".join(frame)
        self.assertNotIn("─", joined)
        self.assertNotIn("…", joined)
        self.assertLessEqual(len(frame), 8)
        for line in frame:
            self.assertLessEqual(watch.display_width(line), 80)


class FollowLiveRunTests(unittest.TestCase):
    def _write(self, directory, name, workers, started_at, finished_at=None):
        p = Path(directory) / name
        p.write_text(json.dumps(
            state(workers, started_at=started_at, finished_at=finished_at)))
        return p

    def test_live_candidate_none_when_all_finished(self):
        with tempfile.TemporaryDirectory() as d:
            self._write(d, "swarm_status.json", [worker("a", "ok")],
                        1000.0, finished_at=1100.0)
            self.assertIsNone(watch.live_state_candidate(Path(d) / "swarm_status.json"))

    def test_live_candidate_tracks_newest(self):
        with tempfile.TemporaryDirectory() as d:
            self._write(d, "swarm_m2_status.json", [worker("b", "running")], 2000.0)
            m3 = self._write(d, "swarm_m3_status.json", [worker("c", "running")], 3000.0)
            self.assertEqual(
                watch.live_state_candidate(Path(d) / "swarm_status.json"), m3)

    def test_should_switch_run(self):
        live_old = state([worker("a", "running")], started_at=1000.0)
        live_new = state([worker("b", "running")], started_at=2000.0)
        done = state([worker("c", "ok")], started_at=500.0, finished_at=600.0)
        self.assertFalse(watch.should_switch_run(None, None))
        self.assertFalse(watch.should_switch_run(None, done))
        self.assertTrue(watch.should_switch_run(None, live_new))
        self.assertTrue(watch.should_switch_run(done, live_new))
        self.assertTrue(watch.should_switch_run(live_old, live_new))
        self.assertFalse(watch.should_switch_run(live_new, live_old))
        self.assertFalse(watch.should_switch_run(live_new, live_new))


if __name__ == "__main__":
    unittest.main()
