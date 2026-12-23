"""Keep a matching accuracy model intact and suppress stale coefficients in the app."""

import json
from pathlib import Path
import sys


def prepare(path, revision):
    model = json.loads(path.read_text())
    if model.get("schema_version") != 1 or model.get("status") not in {
        "calibrated",
        "pending",
    }:
        raise SystemExit("Unsupported accuracy calibration resource")
    if model.get("engine_source_revision") != revision:
        previous = model.get("engine_source_revision")
        path.write_text(
            json.dumps(
                {
                    "schema_version": 1,
                    "status": "pending",
                    "engine_source_revision": revision,
                    "previous_calibration_revision": previous,
                    "reason": "Engine source changed; empirical recalibration required.",
                },
                indent=2,
            )
            + "\n"
        )
        print(
            f"::warning::Accuracy calibration unavailable for engine {revision}; scores remain disabled until recalibration."
        )


if __name__ == "__main__":
    prepare(Path(sys.argv[1]), sys.argv[2])
