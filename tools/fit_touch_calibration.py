"""Offline four-corner calibration calculator; never applies RTL or accesses hardware."""
import argparse
import csv
import datetime
from fractions import Fraction
import hashlib
import io
import json
import math
from pathlib import Path

Q_BITS = 16
Q = 1 << Q_BITS


def nearest(value):
    """Round a Fraction to nearest integer, ties away from zero."""
    value = Fraction(value)
    magnitude = abs(value)
    rounded = (2*magnitude.numerator+magnitude.denominator)//(2*magnitude.denominator)
    return rounded if value >= 0 else -rounded


def fit_axis(raw, expected):
    raw, expected = list(map(Fraction, raw)), list(map(Fraction, expected))
    raw_mean, expected_mean = sum(raw)/len(raw), sum(expected)/len(expected)
    denominator = sum((value-raw_mean)**2 for value in raw)
    if denominator == 0:
        raise ValueError("Degenerate calibration axis")
    slope = sum((x-raw_mean)*(y-expected_mean) for x, y in zip(raw, expected))/denominator
    intercept = expected_mean-slope*raw_mean
    return slope, intercept


def integer_map(raw_x, raw_y, models):
    result = []
    for axis, value, limit in (("x", raw_y, 319), ("y", raw_x, 239)):
        if not 0 <= value <= 4095:
            raise ValueError("Raw ADC code outside 12-bit range")
        model = models[axis]
        acc = model["slope_q16"]*value+model["intercept_q16"]
        result.append(max(0, min(limit, (acc+Q//2)//Q)))
    return tuple(result)


def fit_records(rows, lost_count):
    helper = Path(__file__).with_name("touch_targets.py")
    namespace = {"__name__": "fit_target_validation_snapshot"}
    exec(compile(helper.read_bytes(), str(helper), "exec"), namespace)
    validation = namespace["analyze_targets"](list(rows), lost_count)
    if validation["status"] != "complete_five_bound_targets":
        raise ValueError("Requires complete, clean, bound five-target capture")
    groups = validation["target_results"]
    training, heldout = groups[:4], groups[4]
    models, exact = {}, {}
    for axis, raw_key, expected_key, limit in (
        ("x", "y", "expected_x", 319), ("y", "x", "expected_y", 239)):
        slope, intercept = fit_axis([g["raw"][raw_key] for g in training],
                                    [g[expected_key] for g in training])
        slope_q, intercept_q = nearest(slope*Q), nearest(intercept*Q)
        exact[axis] = slope, intercept
        differences = [abs(Fraction(slope_q*code+intercept_q, Q)-(slope*code+intercept))
                       for code in range(4096)]
        ideal_outputs = [max(0, min(limit, nearest(slope*code+intercept))) for code in range(4096)]
        integer_outputs = [max(0, min(limit, (slope_q*code+intercept_q+Q//2)//Q))
                           for code in range(4096)]
        extrema = sorted((intercept_q, slope_q*4095+intercept_q))
        models[axis] = {"input_axis": "raw_"+raw_key,
            "slope_exact": str(slope), "intercept_exact": str(intercept),
            "slope": float(slope), "intercept": float(intercept),
            "slope_q16": slope_q, "intercept_q16": intercept_q,
            "accumulator_extrema": extrema,
            "signed_32_bit_accumulator_sufficient": all(-(1<<31) <= n < (1<<31) for n in extrema),
            "raw_codes_checked": 4096,
            "maximum_unrounded_quantization_error_exact": str(max(differences)),
            "maximum_unrounded_quantization_error_pixels": float(max(differences)),
            "maximum_integer_output_difference_pixels": max(abs(x-y) for x,y in zip(ideal_outputs,integer_outputs))}
    vectors = []
    for group in groups:
        rx, ry = group["raw"]["x"], group["raw"]["y"]
        expected = group["expected_x"], group["expected_y"]
        floating = [exact[axis][0]*value+exact[axis][1] for axis,value in (("x",ry),("y",rx))]
        integer = integer_map(rx, ry, models)
        vectors.append({"target_id": group["target_id"],
            "usage": "training" if group["target_id"] < 4 else "held_out",
            "raw_x": rx, "raw_y": ry, "expected": list(expected),
            "floating_prediction": list(map(float, floating)),
            "floating_residual_pixels": [float(value-want) for value,want in zip(floating,expected)],
            "q16_prediction": list(integer),
            "q16_residual_pixels": [value-want for value,want in zip(integer,expected)]})
    errors = [v["floating_residual_pixels"] for v in vectors[:4]]
    return {"model": "independent_swapped_axes", "q_bits": Q_BITS,
        "training_target_ids": [g["target_id"] for g in training],
        "held_out_target_ids": [heldout["target_id"]], "models": models, "vectors": vectors,
        "training_rmse_2d_pixels": math.sqrt(sum(x*x+y*y for x,y in errors)/4),
        "training_maximum_radius_pixels": max(math.hypot(x,y) for x,y in errors),
        "held_out_radius_pixels": math.hypot(*vectors[4]["floating_residual_pixels"]),
        "applied_to_rtl": False,
        "limitations": ["Only corner IDs0..3 fit coefficients; center ID4 is held out.",
            "One contact per target does not establish sensor noise, jitter, settling or repeatability.",
            "The held-out center is one validation location, not full-panel calibration signoff."]}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("csv_path", type=Path)
    parser.add_argument("--lost-count", type=int, required=True)
    parser.add_argument("--output-dir", type=Path)
    args = parser.parse_args()
    content = args.csv_path.read_bytes()
    rows = list(csv.DictReader(io.StringIO(content.decode("utf-8-sig"))))
    report = fit_records(rows, args.lost_count)
    helper = Path(__file__).with_name("touch_targets.py")
    report["provenance"] = {"input_csv": str(args.csv_path.resolve()),
        "input_sha256": hashlib.sha256(content).hexdigest(), "lost_count": args.lost_count,
        "calculator_sha256": hashlib.sha256(Path(__file__).read_bytes()).hexdigest(),
        "target_helper_sha256": hashlib.sha256(helper.read_bytes()).hexdigest()}
    out = args.output_dir or (Path(__file__).resolve().parents[1]/"artifacts/recovery"/
        (datetime.datetime.now().strftime("%Y%m%d-%H%M%S-%f")+"-four-corner-calibration"))
    out.mkdir(parents=True, exist_ok=False)
    (out/"touch-events.csv").write_bytes(content)
    (out/"fit_touch_calibration.py").write_bytes(Path(__file__).read_bytes())
    (out/"touch_targets.py").write_bytes(helper.read_bytes())
    (out/"report.json").write_text(json.dumps(report,indent=2),encoding="utf-8")
    print("FIT_REPORT "+str(out/"report.json"))
    print("Training IDs0..3; center ID4 HELD OUT; RTL unchanged")
    print("Q16 coefficients: "+json.dumps({k:[m["slope_q16"],m["intercept_q16"]] for k,m in report["models"].items()}))


if __name__ == "__main__":
    main()
