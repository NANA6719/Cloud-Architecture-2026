import json
from datetime import datetime, timezone, timedelta

KST = timezone(timedelta(hours=9))

def lambda_handler(event, context):
    body = {
        "service": "campus-guide",
        "status": "ok",
        "message": "Campus Guide API is running",
        "path": event.get("rawPath"),
        "time": datetime.now(KST).isoformat(timespec="seconds"),
    }
    return {
        "statusCode": 200,
        "headers": {"Content-Type": "application/json; charset=utf-8"},
        "body": json.dumps(body, ensure_ascii=False),
    }
