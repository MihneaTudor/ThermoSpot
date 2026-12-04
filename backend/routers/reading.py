
from fastapi import APIRouter, Depends, HTTPException
from datetime import datetime, timezone

from database import connect_database

router = APIRouter()


@router.post("/reading")
def create_reading(
    reading: dict,
):
    conn = connect_database()
    cursor = conn.cursor()

    try:
        recorded_at = datetime.fromtimestamp(
            reading["recorded_at"],
            tz=timezone.utc
        ).replace(tzinfo=None)

        columns = [
            "run_id",
            "recorded_at",
            "seq_no",
            "is_suspect"
        ] + [
            f"m_{r}{c}"
            for r in range(8)
            for c in range(8)
        ]

        values = [
            reading["run_id"],
            recorded_at,
            reading.get("seq_no"),
            reading.get("is_suspect", 0)
        ] + [
            reading[f"m_{r}{c}"]
            for r in range(8)
            for c in range(8)
        ]

        sql = f"""
            INSERT INTO readings ({", ".join(columns)})
            VALUES ({", ".join(["%s"] * len(values))})
        """

        cursor.execute(sql, values)
        conn.commit()

        return {
            "message": "Reading created successfully"
        }

    except Exception:
        conn.rollback()
        raise HTTPException(
            status_code=400,
            detail="Could not create reading."
        )

    finally:
        cursor.close()
        conn.close()