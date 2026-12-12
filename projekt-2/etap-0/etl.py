import csv
import io
import json
import sys

import boto3


def arg(name):
    flag = "--" + name
    for i, value in enumerate(sys.argv):
        if value == flag and i + 1 < len(sys.argv):
            return sys.argv[i + 1]
        if value.startswith(flag + "="):
            return value.split("=", 1)[1]
    raise SystemExit("brak argumentu " + flag)


s3 = boto3.client("s3")
body = s3.get_object(Bucket=arg("in_bucket"), Key=arg("in_key"))["Body"].read().decode("utf-8")
rows = list(csv.DictReader(io.StringIO(body)))
result = {
    "zrodlo": arg("in_key"),
    "liczba_wierszy": len(rows),
    "kolumny": list(rows[0].keys()) if rows else [],
    "dane": rows,
}
s3.put_object(
    Bucket=arg("out_bucket"),
    Key=arg("out_key"),
    Body=json.dumps(result, ensure_ascii=False).encode("utf-8"),
    ContentType="application/json",
)
print(json.dumps({"liczba_wierszy": len(rows)}))
