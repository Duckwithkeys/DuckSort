"""Time local ExifTool export batches and verify every result against full Perl."""
import argparse
import asyncio
from contextlib import AsyncExitStack, asynccontextmanager
import hashlib
from pathlib import Path
import random
import runpy
import shutil
import statistics
import subprocess
import tempfile
from time import perf_counter

probe = runpy.run_path(str(Path(__file__).with_name("test-miniperl.py")))


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").digest()


def prepare(photos, work):
    packet = work / "stamp.xmp"
    packet.write_text(probe["PACKET"], encoding="utf-8")
    jobs = []
    for index, photo in enumerate(photos):
        suffix = photo.suffix
        if suffix.lower() == ".cr2" and subprocess.check_output(
            ["exiftool", "-s3", "-FileType", photo.resolve()], timeout=30
        ).strip() == b"JPEG":
            suffix = ".jpg"
            print(f"Using JPEG extension for mislabeled input {index + 1}", flush=True)
        source = work / f"café {index}{suffix}"
        shutil.copyfile(photo, source)
        target = work / f"export{index}{suffix}"
        args = ["-tagsFromFile", str(packet), *probe["TAGS"], str(source), "-o", str(target)]
        ref = subprocess.run([probe["FULL"], probe["TOOL"], "-config", "", *args],
                             cwd=work, env=probe["ENV"], text=True, timeout=30,
                             stdout=subprocess.PIPE, stderr=subprocess.STDOUT, check=True)
        report = [line.strip() for line in ref.stdout.splitlines()]
        repair = f"Warning: [minor] Fixed incorrect URI for xmlns:MicrosoftPhoto - {source}"
        if report == [repair, "1 image files created"]:
            print(f"Reference input {index + 1} rewrites the MicrosoftPhoto namespace")
        elif report != ["1 image files created"]:
            raise RuntimeError(report)
        jobs.append((args, report, target, digest(target)))
        target.unlink()
    return jobs


@asynccontextmanager
async def worker(runtime, work):
    child = await asyncio.create_subprocess_exec(
        runtime / "perl", "-f", "-e", probe["BOOT"], runtime / "lib", probe["TOOL"],
        "-config", "", "-stay_open", "True", "-@", "-", cwd=work, env=probe["ENV"],
        stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    try:
        yield child
        remaining, _ = await asyncio.wait_for(child.communicate(b"-stay_open\nFalse\n"), 10)
        if child.returncode or remaining:
            raise RuntimeError(f"Exit {child.returncode}, trailing output {remaining!r}")
    finally:
        if child.returncode is None:
            child.kill()
            await child.wait()


async def consume(child, queue):
    for number, (args, report, target, _) in queue:
        lines = [*args, "-echo3", "status=${status}", f"-execute{number}", ""]
        child.stdin.write("\n".join(lines).encode())
        await child.stdin.drain()
        for expected in [*report, "status=0", f"{{ready{number}}}"]:
            actual = (await asyncio.wait_for(child.stdout.readline(), 30)).decode().strip()
            if actual != expected:
                raise RuntimeError(f"{target.name} expected {expected!r}, got {actual!r}")


async def measure(runtime, work, count, jobs):
    times = []
    async with AsyncExitStack() as stack:
        start = perf_counter()
        children = [await stack.enter_async_context(worker(runtime, work)) for _ in range(count)]
        for _ in range(2):
            queue = enumerate(jobs, 1)
            async with asyncio.TaskGroup() as tasks:
                for child in children:
                    tasks.create_task(consume(child, queue))
            times.append(perf_counter() - start)
            for _, _, target, expected in jobs:
                if digest(target) != expected:
                    raise ValueError(f"Output differs from full Perl for {target.name}")
                target.unlink()
            start = perf_counter()
    return times


async def benchmark(options, work):
    jobs = prepare(options.photos, work)
    size = sum(path.stat().st_size for path in options.photos) / 2**20
    print(f"{len(jobs)} images, {size:.2f} MiB. Batch times in seconds.", flush=True)
    results = {n: [] for n in options.workers}
    rng = random.Random(21)
    for run in range(options.rounds):
        rng.shuffle(jobs)
        for n in rng.sample(list(results), len(results)):
            cold, warm = await measure(options.runtime.resolve(), work, n, jobs)
            results[n].append((cold, warm))
            print(f"Round {run+1}, {n} workers, new {cold:.4f}, reused {warm:.4f}", flush=True)
    print("Workers  New median  Reused median  Reused images/s  Reused MiB/s")
    for n, rows in sorted(results.items()):
        cold, warm = map(statistics.median, zip(*rows))
        print(f"{n:7} {cold:11.4f} {warm:14.4f} {len(jobs)/warm:16.1f} {size/warm:13.1f}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("runtime", type=Path, help="miniperl runtime directory")
    parser.add_argument("photos", type=Path, nargs="+", help="images to copy to local scratch")
    parser.add_argument("--workers", type=int, nargs="+", default=[1, 2, 3, 4, 6, 8, 10],
                        help="worker counts to compare (place after image paths)")
    parser.add_argument("--rounds", type=int, default=3, help="new and reused batch pairs per count")
    options = parser.parse_args()
    if options.rounds < 1 or not all(1 <= n <= len(options.photos) for n in options.workers):
        parser.error("Use positive rounds and between 1 and the image count workers")
    with tempfile.TemporaryDirectory() as directory:
        asyncio.run(benchmark(options, Path(directory)))
