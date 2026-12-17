import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { copyFile, mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { createInterface } from "node:readline";
import { DefaultExifToolOptions, ExifTool, type WriteTags } from "exiftool-vendored";

// Exercise the packaged runtime without exposing a command that edits originals.
async function probe(source: string) {
    const resources = join(dirname(process.execPath), "../Resources");
    const script = join(resources, "exiftool/exiftool");
    const perl = join(resources, "runtime/bin/perl");
    const tool = new ExifTool({
        maxProcs: 1,
        checkPerl: false,
        ignoreShebang: false,
        exiftoolPath: script,
        processFactory: async () => spawn(perl, [
            script, "-config", "", ...DefaultExifToolOptions.exiftoolArgs
        ], { env: { LANG: "C" } })
    });
    const dir = await mkdtemp(join(tmpdir(), "DuckSort "));
    try {
        const copy = join(dir, "café photo.jpg");
        await copyFile(source, copy);
        const before = await tool.read(copy);
        assert.equal(before.FileType, "JPEG");
        const requests = createInterface({ input: process.stdin });
        for await (const line of requests) {
            const { rating } = JSON.parse(line);
            assert(typeof rating === "number" && Number.isInteger(rating) && rating >= 0 && rating <= 5);
            const edits = { Rating: rating } satisfies WriteTags;
            await tool.write(copy, edits, ["-overwrite_original"]);
            const after = await tool.read(copy, { groupNames: true });
            assert.equal(after["XMP:Rating"], edits.Rating);
            assert.equal(after["File:ImageWidth"], before.ImageWidth);
            assert.equal(after["File:ImageHeight"], before.ImageHeight);
            process.stdout.write(JSON.stringify({ rating: after["XMP:Rating"] }) + "\n");
        }
    } finally {
        await tool.end();
        await rm(dir, { recursive: true });
    }
}

if (process.argv.length !== 3) {
    console.error("Usage: DuckSortMetadataProbe source.jpg");
    process.exitCode = 2;
} else {
    probe(process.argv[2]).catch(error => {
        console.error(error);
        process.exitCode = 1;
    });
}
