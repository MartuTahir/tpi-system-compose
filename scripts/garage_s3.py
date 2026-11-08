#!/usr/bin/env python3
"""S3 operations scripts/garage-seed.sh runs against Garage, inside a throwaway container.

Credentials come from AWS_ACCESS_KEY_ID / AWS_SECRET_ACCESS_KEY in the environment; S3_ENDPOINT
is the Garage S3 API. Never prints a credential or a presigned URL.

  cors <bucket> <origin[,origin...]> [--expire-pending]   CORS for the browser (+ pending/ rule)
  expire <bucket> <prefix|-> <days>                       the bucket's one lifecycle rule (storage.yml `expire`)
  check-expire <bucket> <prefix|-> <days>                 exit 1 unless that rule is the one in place
  upload <bucket> <path> <prefix>                         a file or a directory tree, idempotent
  ls <bucket> [prefix]                                    key, size
"""
from __future__ import annotations

import hashlib
import os
import sys
from pathlib import Path

import boto3
from botocore.config import Config
from botocore.exceptions import ClientError


def client():
    return boto3.client(
        "s3",
        endpoint_url=os.environ.get("S3_ENDPOINT", "http://garage:3900"),
        region_name=os.environ.get("S3_REGION", "garage"),
        config=Config(s3={"addressing_style": "path"}, signature_version="s3v4"),
    )


def cors(s3, bucket: str, origins: str, expire_pending: bool) -> None:
    # One rule per origin: Garage echoes the whole AllowedOrigins list of the matching rule and a
    # browser accepts a single origin (docs/storage.md).
    rules = [{"AllowedOrigins": [o], "AllowedMethods": ["GET", "PUT", "HEAD"], "AllowedHeaders": ["*"],
              "ExposeHeaders": ["ETag"], "MaxAgeSeconds": 3600} for o in origins.split(",") if o]
    s3.put_bucket_cors(Bucket=bucket, CORSConfiguration={"CORSRules": rules})
    print(f"cors:      {bucket} ({len(rules)} origin(s))")
    if expire_pending:
        s3.put_bucket_lifecycle_configuration(Bucket=bucket, LifecycleConfiguration={"Rules": [{
            "ID": "expire-pending-uploads", "Status": "Enabled",
            "Filter": {"Prefix": "pending/"}, "Expiration": {"Days": 1}}]})
        print(f"lifecycle: {bucket} pending/ expires after 1 day")


def expire_rule(prefix: str, days: int) -> dict:
    prefix = "" if prefix == "-" else prefix
    return {"ID": "expire-" + (prefix.strip("/") or "all"), "Status": "Enabled",
            "Filter": {"Prefix": prefix}, "Expiration": {"Days": days}}


def expire(s3, bucket: str, prefix: str, days: int) -> None:
    s3.put_bucket_lifecycle_configuration(Bucket=bucket, LifecycleConfiguration={"Rules": [expire_rule(prefix, days)]})
    print(f"lifecycle: {bucket} {prefix if prefix != '-' else '(all objects)'} expire after {days} day(s)")


def check_expire(s3, bucket: str, prefix: str, days: int) -> bool:
    want = expire_rule(prefix, days)
    try:
        rules = s3.get_bucket_lifecycle_configuration(Bucket=bucket)["Rules"]
    except ClientError:
        rules = []
    ok = len(rules) == 1 and all(rules[0].get(k) == want[k] for k in ("Status", "Expiration"))         and rules[0].get("Filter", {}).get("Prefix", "") == want["Filter"]["Prefix"]
    print(f"{'ok' if ok else 'MISSING or different'}: lifecycle of {bucket}")
    return ok


def md5(path: Path) -> str:
    h = hashlib.md5()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def upload(s3, bucket: str, root: str, prefix: str) -> None:
    base = Path(root)
    files = [base] if base.is_file() else sorted(p for p in base.rglob("*") if p.is_file())
    sent = kept = 0
    for f in files:
        rel = f.name if base.is_file() else f.relative_to(base).as_posix()
        key = f"{prefix.strip('/')}/{rel}" if prefix.strip("/") else rel
        try:
            head = s3.head_object(Bucket=bucket, Key=key)
            if head["ETag"].strip('"') == md5(f):
                kept += 1
                continue
        except ClientError as e:
            if e.response["Error"]["Code"] not in ("404", "NoSuchKey", "NotFound"):
                raise
        import mimetypes
        ctype = mimetypes.guess_type(f.name)[0] or "application/octet-stream"
        s3.upload_file(str(f), bucket, key, ExtraArgs={"ContentType": ctype})
        print(f"uploaded:  s3://{bucket}/{key} ({f.stat().st_size} bytes, {ctype})")
        sent += 1
    print(f"{bucket}: {sent} uploaded, {kept} already there")


def ls(s3, bucket: str, prefix: str) -> None:
    n = 0
    for page in s3.get_paginator("list_objects_v2").paginate(Bucket=bucket, Prefix=prefix):
        for o in page.get("Contents", []):
            print(f"{o['Size']:>10}  {o['Key']}")
            n += 1
    print(f"{n} object(s) in {bucket}/{prefix}")


def main(argv: list[str]) -> int:
    if len(argv) < 2:
        print(__doc__, file=sys.stderr)
        return 2
    s3 = client()
    cmd = argv[0]
    if cmd == "cors":
        cors(s3, argv[1], argv[2], "--expire-pending" in argv[3:])
    elif cmd == "expire":
        expire(s3, argv[1], argv[2], int(argv[3]))
    elif cmd == "check-expire":
        return 0 if check_expire(s3, argv[1], argv[2], int(argv[3])) else 1
    elif cmd == "upload":
        upload(s3, argv[1], argv[2], argv[3] if len(argv) > 3 else "")
    elif cmd == "ls":
        ls(s3, argv[1], argv[2] if len(argv) > 2 else "")
    else:
        print(__doc__, file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
