"""Offline fixed-target association and residuals; never fits calibration."""
TARGETS = ((32, 32), (287, 32), (287, 207), (32, 207), (160, 120))


def _analyze_target_run(rows, lost_count, allow_nonzero_start=False):
    if not 0 <= lost_count <= 0xffffffff:
        raise ValueError("lost_count must be unsigned 32-bit")
    groups, current, issues = [], None, []
    unbound_publications = unbound_conversions = 0
    previous = previous_tick = None
    for row in rows:
        kind, seq, tick = (int(row[name]) for name in ("kind", "sequence", "tick"))
        if kind not in (0, 1, 3, 4, 5):
            raise ValueError("Unsupported record kind")
        if not (0 <= seq <= 0xffffffff and 0 <= tick <= 0xffffffff):
            raise ValueError("Sequence/tick outside unsigned 32-bit range")
        running = int(row["pipeline_reset_n"])
        if running not in (0, 1):
            raise ValueError("pipeline_reset_n must be zero or one")
        if (previous is None and seq != 0 and not allow_nonzero_start) or (previous is not None and seq != ((previous+1) & 0xffffffff)):
            issues.append("sequence_gap_or_partial_epoch")
        if previous_tick is not None and ((tick-previous_tick) & 0xffffffff) >= 0x80000000:
            issues.append("timestamp_backwards_or_ambiguous")
        previous, previous_tick = seq, tick
        if kind == 5:
            if current is not None:
                groups.append(current)
            target_id, x, y = (int(row[name]) for name in ("target_id", "target_x", "target_y"))
            current = {"recorded_group_index": len(groups), "target_id": target_id,
                       "expected_x": x, "expected_y": y,
                       "metadata": {"sequence": seq, "tick": tick, "pipeline_reset_n": running},
                       "conversions": [], "raw": None, "point": None, "issues": []}
            if not 0 <= target_id < len(TARGETS) or (x, y) != TARGETS[target_id]:
                current["issues"].append("unexpected_target_definition")
        elif kind == 3:
            if current is None:
                unbound_conversions += 1
            else:
                current["conversions"].append({"ordinal": int(row["conversion_index"]),
                                               "sequence": seq, "tick": tick})
                if current["raw"] is not None:
                    current["issues"].append("conversion_after_raw_publication")
        elif kind == 0:
            if current is None:
                unbound_publications += 1
            elif current["raw"] is not None:
                current["issues"].append("duplicate_raw_publication")
            else:
                current["raw"] = {"x": int(row["raw_x"]), "y": int(row["raw_y"]),
                                  "sequence": seq, "tick": tick}
        elif kind == 1:
            if current is None:
                unbound_publications += 1
            elif current["raw"] is None:
                current["issues"].append("point_before_raw_publication")
            elif current["point"] is not None:
                current["issues"].append("duplicate_point_publication")
            else:
                current["point"] = {"raw_x": int(row["raw_x"]), "raw_y": int(row["raw_y"]),
                    "calibrated_x": int(row["calibrated_x"]), "calibrated_y": int(row["calibrated_y"]),
                    "sequence": seq, "tick": tick}
        if current is not None and kind != 4 and not running:
            current["issues"].append("reset_inhibited_target_or_publication")
    if current is not None:
        groups.append(current)
    if lost_count:
        issues.append("recorder_reported_lost_events")
    if unbound_publications or unbound_conversions:
        issues.append("unbound_publications_or_conversions")
    ids = [group["target_id"] for group in groups]
    if any(right != left+1 for left, right in zip(ids, ids[1:])):
        issues.append("duplicate_or_nonconsecutive_target_ids")
    issues = sorted(set(issues))
    for group in groups:
        raw, point, conv = group["raw"], group["point"], group["conversions"]
        if conv and [event["ordinal"] for event in conv] != list(range(8)):
            group["issues"].append("incomplete_or_reordered_conversions")
        if raw is None or point is None:
            group["issues"].append("missing_raw_or_point_publication")
        elif (point["raw_x"] != raw["x"] or point["raw_y"] != raw["y"]
              or point["sequence"] != ((raw["sequence"]+1) & 0xffffffff)
              or point["tick"] != ((raw["tick"]+1) & 0xffffffff)):
            group["issues"].append("raw_point_association_mismatch")
        if raw is not None and not (0 <= raw["x"] <= 4095 and 0 <= raw["y"] <= 4095):
            group["issues"].append("raw_coordinate_out_of_range")
        if point is not None:
            x, y = point["calibrated_x"], point["calibrated_y"]
            if not (0 <= x <= 319 and 0 <= y <= 239):
                group["issues"].append("calibrated_coordinate_out_of_range")
            group["recorded_calibration_residual_pixels"] = {
                "x": x-group["expected_x"], "y": y-group["expected_y"]}
        group["issues"] = sorted(set(group["issues"]))
        group["status"] = ("target_binding_verified" if not group["issues"] and not issues
                           else "invalid_or_incomplete_evidence")
    complete = ids == list(range(5)) and all(group["status"] == "target_binding_verified" for group in groups)
    return {"status": "complete_five_bound_targets" if complete else "partial_or_invalid_target_sequence",
            "lost_count": lost_count, "global_issues": issues, "target_results": groups,
            "unbound_publications": unbound_publications, "unbound_conversions": unbound_conversions,
            "calibration_fit_performed": False,
            "limitations": ["Metadata binds recorded acquisition to the controller's fixed logical target; "
                            "it does not prove the pen touched its physical center or validate LCD addressing.",
                            "Residuals use the existing recorded calibration, without fitting new coefficients.",
                            "A later independent held-out target test is required before accepting calibration."]}


def analyze_targets(rows, lost_count):
    """Retain separate runs after an explicit completed five-target sequence.

    A duplicate0 after a partial run stays invalid; no failed trial is hidden.
    Recorder epochs are never cleared by the UI restart.
    """
    rows=list(rows)
    chunks=[];current=[]
    for row in rows:
        if int(row['kind'])==5 and int(row['target_id'])==0 and current:
            prior=_analyze_target_run(current,lost_count,allow_nonzero_start=bool(chunks))
            if prior['status']=='complete_five_bound_targets':
                chunks.append(current);current=[]
        current.append(row)
    chunks.append(current)
    results=[_analyze_target_run(chunk,lost_count,allow_nonzero_start=(i>0))
             for i,chunk in enumerate(chunks)]
    if len(results)==1:
        return results[0]  # Preserve existing single-run API and fit restrictions.
    global_issues=[]
    for left,right in zip(rows,rows[1:]):
        if int(right['sequence'])!=((int(left['sequence'])+1)&0xffffffff):
            global_issues.append('sequence_gap_or_partial_epoch')
        if ((int(right['tick'])-int(left['tick']))&0xffffffff)>=0x80000000:
            global_issues.append('timestamp_backwards_or_ambiguous')
    if lost_count:global_issues.append('recorder_reported_lost_events')
    global_issues=sorted(set(global_issues))
    if global_issues:
        for result in results:
            result['status']='partial_or_invalid_target_sequence'
            result['global_issues']=sorted(set(result['global_issues']+global_issues))
            for group in result['target_results']:group['status']='invalid_or_incomplete_evidence'
    complete=all(result['status']=='complete_five_bound_targets' for result in results)
    return {'status':'complete_multiple_target_runs' if complete else 'partial_or_invalid_target_sequence',
            'run_count':len(results),'runs':results,'lost_count':lost_count,
            'global_issues':global_issues,'calibration_fit_performed':False,
            'limitations':['All runs are retained in recording order; none selected as best.',
                           'UI restart does not clear the recorder; overflow invalidates the epoch.',
                           'Multi-run captures are not accepted by the single-run calibration fitter.']}
