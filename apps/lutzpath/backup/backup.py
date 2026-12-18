"""Take online SQLite snapshots, then stream an encrypted archive to a separate PVC."""
import os
import sqlite3
import subprocess
import tarfile
import tempfile
from contextlib import closing
from datetime import datetime, timezone
from pathlib import Path

state = Path("/state")
output = Path("/backups")
databases = ("users/users.db", "jobs/jobapplications.db", "reminders/reminders.db", "resumes/resumes.db")


def snapshot(source, target):
    with closing(sqlite3.connect(source.as_uri() + "?mode=ro", uri=True)) as live, \
            closing(sqlite3.connect(target)) as copy:
        live.backup(copy, pages=128)
        if copy.execute("PRAGMA integrity_check").fetchall() != [("ok",)]:
            raise RuntimeError(f"Integrity check failed for {source.name}")
        # A restored snapshot must work without any original SQLite sidecar files.
        copy.execute("PRAGMA journal_mode=DELETE")


def backup():
    os.umask(0o077)
    timestamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    final = output / f"lutzpath-{timestamp}.tar.gz.cms"
    with tempfile.TemporaryDirectory() as scratch:
        for name in databases:
            snapshot(state / name, Path(scratch) / Path(name).name)
        keys = sorted((state / "keys").glob("key-*.xml"))
        if not keys:
            raise RuntimeError("No persisted session keys found")
        with tempfile.NamedTemporaryFile(dir=output, prefix=".pending-", delete=False) as encrypted:
            partial = Path(encrypted.name)
            try:
                cmd = ["openssl", "cms", "-encrypt", "-binary", "-stream", "-aes-256-gcm",
                       "-outform", "DER", "/recipient/recipient.pem"]
                with subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=encrypted) as process:
                    with process.stdin as stream, tarfile.open(fileobj=stream, mode="w|gz") as archive:
                        for name in databases:
                            archive.add(Path(scratch) / Path(name).name, arcname=name)
                        for key in keys:
                            archive.add(key, arcname="keys/" + key.name)
                        archive.add(state / "resumes/documents", arcname="resumes/documents")
                    if process.wait() != 0:
                        raise RuntimeError("Archive encryption failed")
                os.fsync(encrypted.fileno())
                partial.replace(final)
            finally:
                partial.unlink(missing_ok=True)
    for old in sorted(output.glob("lutzpath-????????T??????Z.tar.gz.cms"))[:-7]:
        old.unlink()
    print(f"Verified four SQLite snapshots. Encrypted {final.name} ({final.stat().st_size} bytes).")


if __name__ == "__main__":
    backup()
