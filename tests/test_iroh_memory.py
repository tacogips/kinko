"""Test loopback memory verdicts and argument validation without executables."""

from contextlib import redirect_stderr
import io
from pathlib import Path
import unittest
from unittest.mock import patch

import iroh_loopback as loopback
import oracle


def result(footprint, rss):
    return oracle.Result(0, b"", b"", None, None, 0, rss, footprint_bytes=footprint)


def archive(sender, *, rss, receiver=100):
    return {"sender": [result(footprint, rss) for footprint in sender],
            "receiver": [result(receiver, 100)] * 5}


class MemoryVerdict(unittest.TestCase):
    def setUp(self):
        self.old = archive([500, 510, 520, 530, 540], rss=400)

    def test_pass_at_receiver_limit(self):
        new = archive([300, 310, 320, 330, 340], rss=350, receiver=102)
        self.assertEqual(loopback.memory_verdict(self.old, new), "passed")

    def test_sender_median_must_decrease(self):
        new = archive([510, 520, 530, 540, 550], rss=350)
        self.assertEqual(loopback.memory_verdict(self.old, new),
                         "failed: sender median footprint did not decrease")

    def test_receiver_median_must_stay_within_limit(self):
        new = archive([300, 310, 320, 330, 340], rss=350, receiver=103)
        self.assertEqual(loopback.memory_verdict(self.old, new),
                         "failed: receiver median footprint increased by more than 2%")

    def test_sender_footprints_must_be_strictly_separated(self):
        for maximum in (500, 501):
            with self.subTest(maximum=maximum):
                new = archive([300, 310, 320, 330, maximum], rss=350)
                self.assertEqual(loopback.memory_verdict(self.old, new),
                                 "failed: sender footprint ranges overlap or touch")

    def test_equal_or_higher_rss_is_inconclusive_when_footprint_passes(self):
        for rss in (400, 401):
            with self.subTest(rss=rss):
                new = archive([300, 310, 320, 330, 340], rss=rss)
                self.assertEqual(loopback.memory_verdict(self.old, new),
                                 "inconclusive: sender median RSS did not decrease")

    def test_missing_footprint_cannot_pass(self):
        new = archive([0, 310, 320, 330, 340], rss=350)
        self.assertEqual(loopback.memory_verdict(self.old, new), "failed: peak footprint is unavailable")


class MemoryArguments(unittest.TestCase):
    def test_usage_errors_precede_staging_and_signal_handlers(self):
        before, install, size = ["--before", "OLD"], ["--install", "NEW"], ["--size", "8"]
        complete = ["--memory", *before, *install, *size]
        cases = (
            (["--memory", *install, *size], "--memory requires"),
            (["--memory", *before, *size], "--memory requires"),
            (["--memory", *before, *install], "--memory requires"),
            ([*complete, "--bench"], "--memory and --bench cannot be combined"),
            (["--memory", *before, *install, "--size", "16"], "invalid choice"),
            (["--memory", *before, *install, "--size", "eight"], "invalid int value"),
            ([*install, *before], "--before and --size require --memory"),
            ([*install, *size], "--before and --size require --memory"),
        )
        for args, diagnostic in cases:
            with (self.subTest(args=args), redirect_stderr(io.StringIO()) as stderr,
                  patch.object(loopback, "staged") as staged,
                  patch.object(loopback, "memory_trial") as measure,
                  patch.object(loopback.signal, "signal") as signal):
                with self.assertRaises(SystemExit) as error:
                    loopback.main(args)
                self.assertEqual(error.exception.code, 2)
                self.assertIn("error:", stderr.getvalue())
                self.assertIn(diagnostic, stderr.getvalue())
                staged.assert_not_called()
                measure.assert_not_called()
                signal.assert_not_called()

    def test_accepted_modes(self):
        install = ["--install", "NEW"]
        for size in (8, 32, 64):
            args = loopback.parse_args(["--memory", "--before", "OLD", *install, "--size", str(size)])
            self.assertEqual((args.before, args.install, args.size), (Path("OLD"), Path("NEW"), size))
        for flags in ([], install, ["--bench"], [*install, "--bench"]):
            with self.subTest(flags=flags):
                args = loopback.parse_args(flags)
                self.assertFalse(args.memory)
                self.assertEqual(args.bench, "--bench" in flags)
                self.assertEqual(args.install, Path("NEW") if "--install" in flags else None)


if __name__ == "__main__":
    unittest.main()
