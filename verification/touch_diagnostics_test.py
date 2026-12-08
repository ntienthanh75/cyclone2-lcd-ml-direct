"""Synthetic offline analyzer checks; no hardware or external dependencies."""
import copy
import importlib.util
import sys
from pathlib import Path
sys.dont_write_bytecode = True
path = Path(__file__).resolve().parents[1] / "tools/touch_diagnostics.py"
spec = importlib.util.spec_from_file_location("touch_diagnostics", path)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
analyze = module.analyze
ADCS = [1, 4095, 17, 3001, 2048, 77, 4095, 0]


def conversions(values=ADCS):
    return [{"kind": 3, "conversion_index": i, "conversion_axis": i & 1,
             "conversion_adc": value, "pipeline_reset_n": 1}
            for i, value in enumerate(values)]


def publications(x=1540, y=1793):
    return [{"kind": kind, "raw_x": x, "raw_y": y, "pipeline_reset_n": 1,
             "conversion_index": "", "conversion_axis": "", "conversion_adc": ""}
            for kind in (0, 1)]


def stamped(rows):
    rows = copy.deepcopy(rows)
    for i, row in enumerate(rows):
        row["sequence"], row["tick"] = i, i + 100
    return rows


def status(rows, lost=0):
    return analyze(stamped(rows), lost)


valid = status(conversions() + publications())
batch = valid["batches"][0]
assert batch["status"] == "digital_batch_verified"
assert batch["conversion_statistics"]["x"]["floor_mean"] == 1540
assert batch["conversion_statistics"]["y"]["floor_mean"] == 1793
assert batch["conversion_statistics"]["x"]["span"] == 4094
cancelled = status(conversions()[:3] + conversions() + publications())
assert len(cancelled["batches"]) == 2
assert cancelled["batches"][0]["raw"] is None
assert cancelled["batches"][0]["status"] == "unpublished_cancelled_or_epoch_ended"
assert cancelled["batches"][1]["status"] == "digital_batch_verified"
for changed in ("missing", "reordered", "duplicate"):
    rows = conversions()
    if changed == "missing":
        rows.pop(3)
    elif changed == "reordered":
        rows[3], rows[4] = rows[4], rows[3]
    else:
        rows[3]["conversion_index"], rows[3]["conversion_axis"] = 2, 0
    assert status(rows + publications())["batches"][0]["status"] == "invalid_or_incomplete_evidence"
assert "raw_mean_mismatch" in status(conversions() + publications(x=1541))["batches"][0]["issues"]
rows = stamped(conversions() + publications())
rows[4]["sequence"] += 1
gap = analyze(rows, 0)
assert "sequence_gap_or_reordering" in gap["global_issues"]
assert gap["batches"][0]["status"] != "digital_batch_verified"
lost = status(conversions() + publications(), lost=1)
assert "recorder_reported_lost_events" in lost["global_issues"]
assert lost["batches"][0]["status"] != "digital_batch_verified"
rows = conversions()
rows.insert(4, {"kind": 4, "pipeline_reset_n": 1, "irq_n": 0})
assert status(rows + publications())["batches"][0]["status"] == "digital_batch_verified"
rows = stamped(conversions() + publications())
rows[-1]["tick"] += 1
assert "raw_point_association_mismatch" in analyze(rows, 0)["batches"][0]["issues"]
unpublished = status(conversions())
assert unpublished["batches"][0]["status"] == "unpublished_cancelled_or_epoch_ended"
assert unpublished["batches"][0]["raw"] is None
assert len(unpublished["limitations"]) == 3
assert all("sensor_fault" not in key for key in unpublished)
legacy = status(publications())
assert legacy["batches"] == [] and legacy["unassociated_publications"] == 2
for position in (0, 8, 9):
    rows = conversions() + publications()
    rows[position]["pipeline_reset_n"] = 0
    result = status(rows)
    assert result["batches"][0]["status"] != "digital_batch_verified"
    assert "reset_inhibited_publication_or_conversion" in result["batches"][0]["issues"]
for key, value in (("sequence", -1), ("tick", 0x100000000), ("pipeline_reset_n", 2)):
    rows = stamped(conversions() + publications())
    rows[0][key] = value
    try:
        analyze(rows, 0)
    except ValueError:
        pass
    else:
        raise AssertionError("Malformed " + key + " accepted")
# Three batches are descriptive record groups, never inferred physical contacts.
rows = []
for batch_index, shift in enumerate((0, 20, -10)):
    part = conversions([value+shift for value in [1000, 2000]*4])
    part += publications(x=1000+shift, y=2000+shift)
    part[-1].update(lcd_point_valid=int(batch_index == 0), writer_ready=1,
                    writer_accepted=int(batch_index == 0))
    for local_index, row in enumerate(part):
        row["sequence"] = len(rows)
        # Span the unsigned tick wrap without imposing a 200ms requirement.
        row["tick"] = (0xfffffff0 + batch_index*1001600 + local_index) & 0xffffffff
        rows.append(row)
three = analyze(rows, 0)
assert [b["status"] for b in three["batches"]] == ["digital_batch_verified"]*3
assert [b["point"]["lcd_point_valid"] for b in three["batches"]] == [1, 0, 0]
assert [b["point"]["writer_accepted"] for b in three["batches"]] == [1, 0, 0]
assert three["batches"][1]["mean_delta_from_first_recorded_batch"] == {"x": 20, "y": 20}
assert three["batches"][2]["mean_delta_from_first_recorded_batch"] == {"x": -10, "y": -10}
assert three["batches"][1]["timing"]["elapsed_from_first_batch_ticks"] == 1001600
assert three["batches"][2]["timing"]["elapsed_from_first_batch_ms"] == 400.64
assert three["batches"][1]["timing"]["previous_raw_to_first_conversion_ticks"] == 1001592
assert three["batch_comparison"]["diagnostic_image_and_sampling_mode"] == "unknown_from_csv_alone"
assert three["batch_comparison"]["observed_chain_status"] == "no_recorded_idle_high_or_reset"
# A high idle IRQ separates records without invalidating correct arithmetic.
interrupted = copy.deepcopy(rows)
interrupted.insert(10, {"kind": 4, "pipeline_reset_n": 1, "irq_n": 1,
                        "tick": rows[9]["tick"]+1})
for i, row in enumerate(interrupted):
    row["sequence"] = i
report = analyze(interrupted, 0)
assert report["batch_comparison"]["observed_chain_status"] == "interrupted"
assert report["batches"][1]["between_previous_and_this_batch"]["interrupted_chain"]
assert len(report["batches"][1]["between_previous_and_this_batch"]["idle_irq_observations"]) == 1
assert [b["status"] for b in report["batches"]] == ["digital_batch_verified"]*3
interrupted[10]["irq_n"] = 0
interrupted[10]["pipeline_reset_n"] = 0
report = analyze(interrupted, 0)
assert report["batch_comparison"]["observed_chain_status"] == "interrupted"
assert report["batches"][1]["between_previous_and_this_batch"]["interrupted_chain"]
# Fixed-target binding is available without diagnostic ADC events.
path = Path(__file__).resolve().parents[1] / "tools/touch_targets.py"
spec = importlib.util.spec_from_file_location("touch_targets", path)
target_module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(target_module)


def target_rows(target_ids=range(5)):
    rows = []
    for target_id in target_ids:
        x, y = target_module.TARGETS[target_id]
        rows.append({"kind": 5, "pipeline_reset_n": 1, "target_id": target_id,
                     "target_x": x, "target_y": y})
        pair = publications()
        pair[1].update(calibrated_x=x+target_id, calibrated_y=y-target_id)
        rows += pair
    return stamped(rows)


targets = target_module.analyze_targets(target_rows(), 0)
assert targets["status"] == "complete_five_bound_targets"
assert targets["calibration_fit_performed"] is False
assert len(targets["target_results"]) == 5
assert targets["target_results"][4]["recorded_calibration_residual_pixels"] == {"x": 4, "y": -4}
assert all(group["status"] == "target_binding_verified" for group in targets["target_results"])
# The existing ADC analyzer must also tolerate kind5 in a detailed capture.
rows = target_rows([0])
rows = stamped([rows[0]] + conversions() + rows[1:])
assert analyze(rows, 0)["batches"][0]["status"] == "digital_batch_verified"
assert target_module.analyze_targets(rows, 0)["target_results"][0]["status"] == "target_binding_verified"
assert target_module.analyze_targets(target_rows(), 1)["status"] != "complete_five_bound_targets"
rows = target_rows()
rows[4]["sequence"] += 1
assert "sequence_gap_or_partial_epoch" in target_module.analyze_targets(rows, 0)["global_issues"]
rows = target_rows([0])
rows[0]["target_x"] += 1
assert "unexpected_target_definition" in target_module.analyze_targets(rows, 0)["target_results"][0]["issues"]
rows = target_rows([0])
rows[0]["pipeline_reset_n"] = 0
assert target_module.analyze_targets(rows, 0)["target_results"][0]["status"] != "target_binding_verified"
rows = target_rows([0])
rows[-1]["raw_x"] += 1
assert "raw_point_association_mismatch" in target_module.analyze_targets(rows, 0)["target_results"][0]["issues"]
rows = target_rows([0])
rows = stamped(rows[1:])
assert target_module.analyze_targets(rows, 0)["unbound_publications"] == 2
rows = target_rows([0, 0])
assert "duplicate_or_nonconsecutive_target_ids" in target_module.analyze_targets(rows, 0)["global_issues"]
rows = target_rows([0, 2])
assert "duplicate_or_nonconsecutive_target_ids" in target_module.analyze_targets(rows, 0)["global_issues"]
rows = target_rows([0])
rows = stamped(rows[:1] + rows[2:] + rows[1:] + rows[2:])
assert "point_before_raw_publication" in target_module.analyze_targets(rows, 0)["target_results"][0]["issues"]
print("PASS: diagnostic means, attribution, cancellation, ordering, loss, IRQ interleave, "
      "legacy rows, reset inhibition, numeric bounds, three-batch comparisons, wrapped timing, "
      "LCD flags, interrupted chains, fixed-target binding/residuals and physical-inference limits")

# Restart after a completed test retains separate epochs without hiding failures.
two=stamped(target_rows()+target_rows())
result=target_module.analyze_targets(two,0)
assert result['status']=='complete_multiple_target_runs' and result['run_count']==2
assert len(result['runs'][0]['target_results'])==5 and len(result['runs'][1]['target_results'])==5
assert result['runs'][1]['target_results'][0]['metadata']['sequence']==15
bad=copy.deepcopy(two);bad[15]['sequence']+=1
assert target_module.analyze_targets(bad,0)['status']!='complete_multiple_target_runs'
assert target_module.analyze_targets(two,1)['status']!='complete_multiple_target_runs'
partial=stamped(target_rows()+target_rows([0,1]))
result=target_module.analyze_targets(partial,0)
assert result['run_count']==2 and result['runs'][0]['status']=='complete_five_bound_targets'
assert result['runs'][1]['status']=='partial_or_invalid_target_sequence'
print('PASS: completed-run restart retains both trials, partial restart/gaps/loss never hidden')

# The three-batch hold requires fixed-center binding and no observed idle pen-up.
hold_rows=[]
for k in range(3):
    part=[{'kind':5,'target_id':4,'target_x':160,'target_y':120,'pipeline_reset_n':1}]
    part+=conversions([1000+k*10,2000+k*10]*4)+publications(1000+k*10,2000+k*10)
    part[-1].update(calibrated_x=160+k,calibrated_y=120-k)
    hold_rows+=part
hold_rows=stamped(hold_rows)
hold=module.analyze_hold(hold_rows,0)
assert hold['status']=='complete_three_batch_center_hold'
assert hold['mapped_points']==[{'x':160,'y':120},{'x':161,'y':119},{'x':162,'y':118}]
assert module.analyze_hold(hold_rows[:11],0)['status']=='incomplete_or_interrupted_center_hold'
bad=copy.deepcopy(hold_rows);bad[11]['target_id']=0
assert 'wrong_or_reset_inhibited_center_target' in module.analyze_hold(bad,0)['issues']
bad=copy.deepcopy(hold_rows);bad.insert(11,{'kind':4,'irq_n':1,'pipeline_reset_n':1});bad=stamped(bad)
assert 'idle_penup_observed_between_batches' in module.analyze_hold(bad,0)['issues']
assert module.analyze_hold(hold_rows,1)['status']=='incomplete_or_interrupted_center_hold'
print('PASS: center hold batch counts, metadata binding, mapped vectors, release interruption and loss refusal')

# A clean three-batch suffix must not hide unknown earlier publications.
prefixed=stamped(publications()+copy.deepcopy(hold_rows))
result=module.analyze_hold(prefixed,0)
assert result['status']=='incomplete_or_interrupted_center_hold'
assert 'unassociated_raw_or_point_publications' in result['issues']
assert 'expected_exactly_three_raw_point_pairs' in result['issues']
print('PASS: center hold refuses unknown publication prefixes instead of hiding them')
