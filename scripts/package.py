#!/usr/bin/env python3
"""Stage and smoke-test a Termcade release bundle without network services."""

import argparse
import hashlib
import os
from pathlib import Path
import re
import shutil
import subprocess
import tarfile
import tempfile
import tomllib
import zipfile

ROOT = Path(__file__).resolve().parents[1]
TAG = re.compile(r"v(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)")
PLATFORMS = ("linux-x64", "windows-x64", "macos-arm64", "macos-x64")
REQUIRED_GAMES = {
    "2048", "chess", "match-three", "minesweeper", "prism-break", "stackfall", "tic-tac-toe",
}


def checked_file(path):
    if path.is_symlink() or not path.is_file():
        raise ValueError(f"Not a regular file: {path}")
    return path


def bundle(args):
    if not TAG.fullmatch(args.tag):
        raise ValueError("Tag must be vMAJOR.MINOR.PATCH with no leading zeroes")
    with (ROOT / "Cargo.toml").open("rb") as manifest:
        expected = "v" + tomllib.load(manifest)["package"]["version"]
    if args.tag != expected:
        raise ValueError(f"Tag must match Cargo.toml: expected {expected}")
    windows = args.platform == "windows-x64"
    executable = "termcade.exe" if windows else "termcade"
    name = f"Termcade-{args.tag}-{args.platform}"
    destination = args.output_dir / (name + (".zip" if windows else ".tar.gz"))
    games = sorted(path for path in (ROOT / "games").glob("*.lua"))
    missing = REQUIRED_GAMES - {path.stem for path in games}
    if missing:
        raise ValueError("Missing game files: " + ", ".join(sorted(missing)))
    with tempfile.TemporaryDirectory(prefix="termcade-package-") as directory:
        work = Path(directory)
        stage = work / name
        stage.mkdir()
        (stage / "games").mkdir()
        binary = stage / executable
        shutil.copyfile(checked_file(args.binary), binary)
        binary.chmod(0o755)
        for source in games:
            shutil.copyfile(checked_file(source), stage / "games" / source.name)
        shutil.copyfile(checked_file(ROOT / "LICENSE"), stage / "LICENSE")
        start = ".\\termcade.exe" if windows else "./termcade"
        (stage / "START-HERE.txt").write_text(
            "Termcade\n\n"
            "Extract the entire archive and keep games next to the executable.\n"
            f"Open a terminal in the extracted folder and run: {start}\n"
            "In the library, use arrow keys and Enter to start a game.\n"
            "Press ? for help and Ctrl+C to quit.\n",
            encoding="utf-8",
        )
        result = subprocess.run(
            [str(binary), "--list"],
            cwd=work,
            env={**os.environ, "XDG_DATA_HOME": str(work / "xdg"), "NO_COLOR": "1"},
            check=True,
            text=True,
            encoding="utf-8",
            capture_output=True,
            timeout=30,
        )
        if result.stderr.strip():
            raise ValueError("Packaged cartridge diagnostics: " + result.stderr.strip())
        seen = {line.partition("\t")[0] for line in result.stdout.splitlines()}
        if seen != {path.stem for path in games}:
            raise ValueError(f"Packaged --list reported {sorted(seen)!r}")
        args.output_dir.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=args.output_dir) as temporary:
            archive = Path(temporary) / destination.name
            if windows:
                with zipfile.ZipFile(archive, "w", zipfile.ZIP_DEFLATED) as output:
                    for member in sorted(stage.rglob("*")):
                        if member.is_file():
                            output.write(member, member.relative_to(work).as_posix())
            else:
                with tarfile.open(archive, "w:gz") as output:
                    output.add(stage, arcname=name)
            archive.replace(destination)
    return destination


def checksums(directory):
    pattern = re.compile(
        r"Termcade-v(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)"
        r"-(?:(?:linux-x64|macos-arm64|macos-x64)\.tar\.gz|windows-x64\.zip)",
    )
    archives = sorted(path for path in directory.iterdir() if pattern.fullmatch(path.name))
    if not archives:
        raise ValueError("No matching Termcade archives in " + str(directory))
    lines = []
    for path in archives:
        with checked_file(path).open("rb") as stream:
            digest = hashlib.file_digest(stream, "sha256").hexdigest()
        lines.append(f"{digest}  {path.name}\n")
    output = directory / "SHA256SUMS"
    output.write_text("".join(lines), encoding="ascii", newline="\n")
    return output


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tag")
    parser.add_argument("--platform", choices=PLATFORMS)
    parser.add_argument("--binary", type=Path)
    parser.add_argument("--output-dir", type=Path, default=Path("dist"))
    parser.add_argument("--checksums", action="store_true")
    args = parser.parse_args()
    if args.checksums:
        if any((args.tag, args.platform, args.binary)):
            parser.error("--checksums only takes --output-dir")
    elif not all((args.tag, args.platform, args.binary)):
        parser.error("packaging requires --tag, --platform, and --binary")
    try:
        print(checksums(args.output_dir) if args.checksums else bundle(args))
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        parser.exit(1, f"Packaging failed: {error}\n")


if __name__ == "__main__":
    main()
