"""Pure offline protocol-1 diagnostic analysis; no hardware access."""
import argparse
import csv
import json


def analyze(rows, lost_count):
    if not 0 <= lost_count <= 0xffffffff:
        raise ValueError("lost_count must be an unsigned 32-bit value")
    batches, current, global_issues = [], None, []
    unassociated, previous, previous_tick = 0, None, None
    observations = []

    def number(row, key):
        return int(row[key])

    def finish():
        nonlocal current
        if current is not None:
            batches.append(current)
            current = None

    for row in rows:
        kind = number(row, "kind")
        if kind not in (0, 1, 3, 4, 5):
            raise ValueError("Unsupported event kind: " + str(kind))
        seq, tick = number(row, "sequence"), number(row, "tick")
        if not (0 <= seq <= 0xffffffff and 0 <= tick <= 0xffffffff):
            raise ValueError("Sequence and tick must be unsigned 32-bit values")
        running = number(row, "pipeline_reset_n")
        if running not in (0, 1):
            raise ValueError("pipeline_reset_n must be zero or one")
        if previous is None:
            if seq != 0:
                global_issues.append("epoch_does_not_start_at_sequence_zero")
        elif seq != ((previous + 1) & 0xffffffff):
            global_issues.append("sequence_gap_or_reordering")
        if previous_tick is not None and ((tick-previous_tick) & 0xffffffff) >= 0x80000000:
            global_issues.append("timestamp_backwards_or_ambiguous")
        previous, previous_tick = seq, tick
        irq = number(row, "irq_n") if kind == 4 else None
        if irq is not None and irq not in (0, 1):
            raise ValueError("irq_n must be zero or one")
        observations.append({"kind": kind, "sequence": seq, "tick": tick,
                             "pipeline_reset_n": running, "irq_n": irq})

        if kind == 3:
            ordinal = number(row, "conversion_index")
            adc = number(row, "conversion_adc")
            if not 0 <= ordinal <= 7 or not 0 <= adc <= 4095:
                raise ValueError("Conversion field outside valid range")
            if ordinal == 0:
                finish()
            if current is None:
                current = {"index": len(batches), "conversions": [],
                           "raw": None, "point": None, "issues": []}
            if current["raw"] is not None:
                current["issues"].append("conversion_after_publication")
            axis = row.get("conversion_axis", "")
            if axis != "" and int(axis) != (ordinal & 1):
                current["issues"].append("axis_ordinal_mismatch")
            current["conversions"].append({"ordinal": ordinal, "adc": adc,
                "sequence": seq, "tick": tick, "pipeline_reset_n": running})
        elif kind == 0:
            if current is None:
                unassociated += 1
            elif current["raw"] is not None:
                current["issues"].append("duplicate_raw_publication")
            else:
                current["raw"] = {"x": number(row, "raw_x"), "y": number(row, "raw_y"),
                    "sequence": seq, "tick": tick, "pipeline_reset_n": running}
        elif kind == 1:
            if current is None or current["raw"] is None:
                unassociated += 1
            elif current["point"] is not None:
                current["issues"].append("duplicate_point_publication")
            else:
                current["point"] = {"raw_x": number(row, "raw_x"),
                    "raw_y": number(row, "raw_y"), "sequence": seq,
                    "tick": tick, "pipeline_reset_n": running}
                for name in ("lcd_point_valid", "writer_ready", "writer_accepted"):
                    value = row.get(name, "")
                    flag = int(value) if value != "" else None
                    if flag is not None and flag not in (0, 1):
                        raise ValueError(name + " must be zero or one")
                    current["point"][name] = flag
        # Kind4 records idle IRQ observations, not target or contact identities.
        if kind != 4 and not running and current is not None:
            current["issues"].append("reset_inhibited_publication_or_conversion")
    finish()

    if lost_count:
        global_issues.append("recorder_reported_lost_events")
    global_issues = sorted(set(global_issues))
    for batch in batches:
        conv, raw, point = batch["conversions"], batch["raw"], batch["point"]
        ordered = [c["ordinal"] for c in conv] == list(range(8))
        batch["ordered_eight_conversions"] = ordered
        if not ordered:
            batch["issues"].append("missing_duplicate_or_out_of_order_conversion")
        if ordered:
            xs, ys = [c["adc"] for c in conv[0::2]], [c["adc"] for c in conv[1::2]]
            batch["conversion_statistics"] = {
                axis: {"minimum": min(values), "maximum": max(values),
                       "span": max(values)-min(values), "floor_mean": sum(values)//4}
                for axis, values in (("x", xs), ("y", ys))}
            if raw is not None and (raw["x"] != sum(xs)//4 or raw["y"] != sum(ys)//4):
                batch["issues"].append("raw_mean_mismatch")
        if raw is not None and conv:
            if ((raw["sequence"]-conv[-1]["sequence"]) & 0xffffffff) >= 0x80000000:
                batch["issues"].append("raw_precedes_last_conversion")
        if raw is not None and point is not None:
            if (point["raw_x"] != raw["x"] or point["raw_y"] != raw["y"]
                or point["sequence"] != ((raw["sequence"]+1) & 0xffffffff)
                or point["tick"] != ((raw["tick"]+1) & 0xffffffff)):
                batch["issues"].append("raw_point_association_mismatch")
        batch["issues"] = sorted(set(batch["issues"]))
        if raw is None:
            batch["status"] = "unpublished_cancelled_or_epoch_ended"
        elif point is None:
            batch["status"] = "point_missing_or_epoch_ended"
        elif batch["issues"] or global_issues:
            batch["status"] = "invalid_or_incomplete_evidence"
        else:
            batch["status"] = "digital_batch_verified"
    return {"lost_count": lost_count, "global_issues": global_issues,
        "unassociated_publications": unassociated, "batches": batches,
        "batch_comparison": compare_batches(batches, observations, global_issues),
        "limitations": [
            "Within-batch ADC span is not controlled stationary-pen jitter.",
            "Idle IRQ events are synchronized observations, not pin waveforms.",
            "No sensor fault, analog settling, target position or calibration "
            "correctness is established by this analysis."]}


def compare_batches(batches, observations, global_issues):
    """Describe recorded batches; never infer sampling configuration or contact ID."""
    reference_tick = batches[0]["conversions"][0]["tick"] if batches else None
    reference_stats = batches[0].get("conversion_statistics") if batches else None
    any_interrupted = False
    for index, batch in enumerate(batches):
        first, last = batch["conversions"][0], batch["conversions"][-1]
        timing = {"first_recorded_conversion_tick": first["tick"],
                  "last_recorded_conversion_tick": last["tick"]}
        elapsed = (first["tick"]-reference_tick) & 0xffffffff
        timing.update(elapsed_from_first_batch_ticks=elapsed,
                      elapsed_from_first_batch_ms=elapsed/5000)
        stats = batch.get("conversion_statistics")
        batch["mean_delta_from_first_recorded_batch"] = (
            {axis: stats[axis]["floor_mean"]-reference_stats[axis]["floor_mean"]
             for axis in ("x", "y")} if stats and reference_stats else None)
        between = {"idle_irq_observations": [], "interrupted_chain": False}
        if index:
            previous = batches[index-1]
            previous_first = previous["conversions"][0]
            interval = (first["tick"]-previous_first["tick"]) & 0xffffffff
            timing.update(previous_first_conversion_to_first_ticks=interval,
                          previous_first_conversion_to_first_ms=interval/5000)
            if previous["raw"] is not None:
                delay = (first["tick"]-previous["raw"]["tick"]) & 0xffffffff
                timing.update(previous_raw_to_first_conversion_ticks=delay,
                              previous_raw_to_first_conversion_ms=delay/5000)
            start = previous["raw"] or previous["conversions"][-1]
            width = (first["sequence"]-start["sequence"]) & 0xffffffff
            segment = [event for event in observations
                       if ((event["sequence"]-start["sequence"]) & 0xffffffff) <= width]
            between["idle_irq_observations"] = [event for event in segment if event["kind"] == 4]
            between["interrupted_chain"] = any(
                event["pipeline_reset_n"] == 0 or (event["kind"] == 4 and event["irq_n"] == 1)
                for event in segment)
            any_interrupted |= between["interrupted_chain"]
        batch["timing"] = timing
        batch["between_previous_and_this_batch"] = between
    return {"status": "descriptive_only_contact_identity_unproven",
            "diagnostic_image_and_sampling_mode": "unknown_from_csv_alone",
            "clock_hz": 5000000, "recorded_batch_count": len(batches),
            "observed_chain_status": ("insufficient_batches" if len(batches) < 2 else
                "interrupted" if any_interrupted else "no_recorded_idle_high_or_reset"),
            "global_evidence_issues": list(global_issues),
            "warning": "Batch indices are record order, not proven contacts. Timing uses "
                       "modulo-32-bit ticks and conversion completion events. Missing IRQ "
                       "observations do not prove uninterrupted physical contact."}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("csv_path")
    parser.add_argument("--lost-count", type=int, required=True)
    args = parser.parse_args()
    with open(args.csv_path, encoding="utf-8-sig", newline="") as stream:
        result = analyze(csv.DictReader(stream), args.lost_count)
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()


def analyze_hold(rows,lost_count):
    """Bounded initial/held comparison, without a noise/accuracy pass claim."""
    rows=list(rows);detail=analyze(rows,lost_count);batches=detail['batches'];issues=[]
    metadata=[row for row in rows if int(row['kind'])==5]
    if len(batches)!=3:issues.append('expected_three_adc_batches')
    if detail['unassociated_publications']:issues.append('unassociated_raw_or_point_publications')
    if sum(int(r['kind'])==0 for r in rows)!=3 or sum(int(r['kind'])==1 for r in rows)!=3:
        issues.append('expected_exactly_three_raw_point_pairs')
    if len(metadata)!=3:issues.append('expected_three_center_metadata_records')
    if detail['global_issues']:issues.extend(detail['global_issues'])
    if any(batch['status']!='digital_batch_verified' for batch in batches):issues.append('incomplete_digital_batch')
    previous_end=-1
    for meta,batch in zip(metadata,batches):
        if (int(meta['target_id']),int(meta['target_x']),int(meta['target_y']))!=(4,160,120) or int(meta['pipeline_reset_n'])!=1:
            issues.append('wrong_or_reset_inhibited_center_target')
        conv=batch['conversions'];seq=int(meta['sequence'])
        if not conv or not(previous_end<seq<conv[0]['sequence']):issues.append('center_metadata_batch_binding_mismatch')
        previous_end=batch['point']['sequence'] if batch['point'] else conv[-1]['sequence'] if conv else seq
    start=int(metadata[0]['sequence']) if metadata else 0
    end=batches[-1]['raw']['sequence'] if batches and batches[-1]['raw'] else 0xffffffff
    idle_high=[{'sequence':int(row['sequence']),'tick':int(row['tick'])} for row in rows
               if int(row['kind'])==4 and row['irq_n']!='' and int(row['irq_n'])==1 and start<int(row['sequence'])<end]
    if idle_high:issues.append('idle_penup_observed_between_batches')
    byseq={int(row['sequence']):row for row in rows};mapped=[]
    for batch in batches:
        if batch['point']:
            row=byseq[batch['point']['sequence']]
            mapped.append({'x':int(row['calibrated_x']),'y':int(row['calibrated_y'])})
    return {'status':'complete_three_batch_center_hold' if not issues else 'incomplete_or_interrupted_center_hold',
            'issues':sorted(set(issues)),'recorded_batches':len(batches),'target':[160,120],
            'mapped_points':mapped,'idle_penup_between_batches':idle_high,
            'batch_statistics':[{'index':b['index'],'status':b['status'],
                                 'conversion_statistics':b.get('conversion_statistics'),
                                 'timing':b.get('timing'),
                                 'mean_delta_from_first_recorded_batch':b.get('mean_delta_from_first_recorded_batch')}
                                for b in batches],
            'calibration_fit_performed':False,
            'capture_scope':'retained acquisition window; a publication-end stop does not record later release or DONE history',
            'limitations':['No observed idle pen-up is not proof of physical contact during ADC conversion.',
                           'Three batches describe this requested hold only; no stationary-jitter acceptance threshold is applied.',
                           'Do not infer analog settling, sensor fault or new calibration coefficients from this report alone.']}
