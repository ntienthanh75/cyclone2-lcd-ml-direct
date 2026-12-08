"""Synthetic exact-fit checks; does not program or change RTL."""
import copy
import importlib.util
from pathlib import Path
import sys
sys.dont_write_bytecode = True
ROOT=Path(__file__).resolve().parents[1]
spec=importlib.util.spec_from_file_location("fit_touch_calibration",ROOT/"tools/fit_touch_calibration.py")
module=importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


def fixture():
    rows=[]
    for i,(x,y) in enumerate(((32,32),(287,32),(287,207),(32,207),(160,120))):
        rx,ry=100+10*y,4000-10*x
        rows += [{"kind":5,"target_id":i,"target_x":x,"target_y":y,"pipeline_reset_n":1},
                 {"kind":0,"raw_x":rx,"raw_y":ry,"pipeline_reset_n":1},
                 {"kind":1,"raw_x":rx,"raw_y":ry,"calibrated_x":x,"calibrated_y":y,"pipeline_reset_n":1}]
    for i,row in enumerate(rows):
        row["sequence"],row["tick"]=i,100+i
    return rows


rows=fixture()
report=module.fit_records(rows,0)
assert report["training_target_ids"]==[0,1,2,3]
assert report["held_out_target_ids"]==[4]
assert report["models"]["x"]["slope_exact"]=="-1/10"
assert report["models"]["x"]["intercept_exact"]=="400"
assert report["models"]["y"]["slope_exact"]=="1/10"
assert report["models"]["y"]["intercept_exact"]=="-10"
assert report["models"]["x"]["input_axis"]=="raw_y"
assert report["models"]["y"]["input_axis"]=="raw_x"
assert report["training_rmse_2d_pixels"]==0
assert report["held_out_radius_pixels"]==0
changed=copy.deepcopy(rows)
changed[13]["raw_x"]+=100
changed[14]["raw_x"]+=100
other=module.fit_records(changed,0)
assert report["models"]==other["models"],"Heldout point influenced fit coefficients"
assert other["held_out_radius_pixels"]==10
assert other["training_rmse_2d_pixels"]==0
models=report["models"]
assert module.integer_map(0,4095,models)==(0,0)
assert module.integer_map(4095,0,models)==(319,239)
previous_x,previous_y=319,0
for raw in range(4096):
    x,y=module.integer_map(raw,raw,models)
    assert 0<=x<=319 and 0<=y<=239
    assert x<=previous_x and y>=previous_y
    previous_x,previous_y=x,y
    assert module.integer_map(0,raw,models)[0]==x
    assert module.integer_map(raw,0,models)[1]==y
for model in models.values():
    assert model["raw_codes_checked"]==4096
    assert model["maximum_unrounded_quantization_error_pixels"]<0.04
    assert model["maximum_integer_output_difference_pixels"]<=1
    assert model["signed_32_bit_accumulator_sufficient"]
for bad_rows,lost in ((rows,1),(rows[:-1],0)):
    try:
        module.fit_records(bad_rows,lost)
    except ValueError:
        pass
    else:
        raise AssertionError("Unclean/incomplete capture was fitted")
assert not report["applied_to_rtl"]
print("PASS: four-corner-only exact fitting, heldout coefficient independence, swapped orientation, "
      "4096-code monotonic/clamp/quantization bounds and unclean capture refusal")
