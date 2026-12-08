"""Bounded, logged JTAG capture operations. Does not program hardware."""
import argparse
import csv
import datetime
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys

ROOT=Path(__file__).resolve().parents[1]
STP=Path(r'D:\Program\altera\13.0sp1\quartus\bin64\quartus_stp.exe')
p=argparse.ArgumentParser(description=__doc__)
p.add_argument('action',choices=['smoke','arm','arm-detail','dump'])
a=p.parse_args()
out=ROOT/'artifacts/recovery'/(datetime.datetime.now().strftime('%Y%m%d-%H%M%S-%f')+'-touch-'+a.action)
out.mkdir(parents=True,exist_ok=False)
analyzer=ROOT/'tools/touch_diagnostics.py'
analyzer_bytes=analyzer.read_bytes()
saved_analyzer=out/'touch_diagnostics.py'
saved_analyzer.write_bytes(analyzer_bytes)
target_analyzer_bytes=(ROOT/'tools/touch_targets.py').read_bytes()
saved_target_analyzer=out/'touch_targets.py'
saved_target_analyzer.write_bytes(target_analyzer_bytes)
script=ROOT/'tools/touch_capture.tcl'
content=script.read_bytes();saved=out/'touch_capture.tcl';saved.write_bytes(content)
cmd=[str(STP),'-t',str(saved),a.action,str(out/'touch-events.csv')]
m={'action':a.action,'command':cmd,'script_sha256':hashlib.sha256(content).hexdigest(),
   'analyzer_sha256':hashlib.sha256(analyzer_bytes).hexdigest(),
   'target_analyzer_sha256':hashlib.sha256(target_analyzer_bytes).hexdigest(),
   'clock_hz':5000000,'capacity_events':64,'programs_hardware':False,
   'image_identity':'Quartus-reported HDBG instance protocol1 width16/160; see programming receipt for SOF identity'}
try:
    result=subprocess.run(cmd,cwd=ROOT,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,
                          text=True,timeout=120)
    code,log=result.returncode,result.stdout
except subprocess.TimeoutExpired as e:
    partial=e.stdout or b''
    log=partial.decode(errors='replace') if isinstance(partial,bytes) else partial
    code,log=124,log+'\nFAIL: host timeout\n'
(out/'quartus-stp.log').write_text(log,encoding='utf-8')
m['returncode']=code
status=re.search(r'CAPTURE_STATUS count=(\d+) lost=(\d+) next_sequence=(\d+) full=(\d+)',log)
if status:
    m['status']=dict(zip(['count','lost','next_sequence','full'],map(int,status.groups())))
    m['clock_note']='32-bit ticks wrap modulo 2^32 after 858.9934592 seconds'
    with (out/'touch-events.csv').open(encoding='utf-8',newline='') as f:
        rows=list(csv.DictReader(f))
    points=[{k:int(v) for k,v in row.items() if v!=''} for row in rows if row['kind']=='1']
    m['points']=points
    if any(row['kind'] in ('3','4') for row in rows):
        # Analyze exactly the saved helper bytes, even if the working file changes.
        namespace={'__name__':'capture_analysis_snapshot'}
        exec(compile(analyzer_bytes,str(saved_analyzer),'exec'),namespace)
        detail=namespace['analyze'](rows,m['status']['lost'])
        (out/'conversion-analysis.json').write_text(json.dumps(detail,indent=2),encoding='utf-8')
        m['conversion_analysis']='conversion-analysis.json' 
        center_meta=[row for row in rows if row['kind']=='5']
        if center_meta and all(row['target_id']=='4' for row in center_meta):
            hold=namespace['analyze_hold'](rows,m['status']['lost'])
            (out/'hold-analysis.json').write_text(json.dumps(hold,indent=2),encoding='utf-8')
            m['hold_analysis']='hold-analysis.json'
            m['hold_status']=hold['status']

    if any(row['kind']=='5' for row in rows):
        namespace={'__name__':'target_analysis_snapshot'}
        exec(compile(target_analyzer_bytes,str(saved_target_analyzer),'exec'),namespace)
        targets=namespace['analyze_targets'](rows,m['status']['lost'])
        (out/'target-analysis.json').write_text(json.dumps(targets,indent=2),encoding='utf-8')
        m['target_analysis']='target-analysis.json'
        m['target_sequence_status']=targets['status']
        m['writer_acceptance_note']='Fixed targets drive the LCD; measured touch points are intentionally not offered to the writer. Writer rejection is not lost target capture.'
    if points:
        m['observed_spread']={key:max(x[key] for x in points)-min(x[key] for x in points)
                              for key in ['raw_x','raw_y','calibrated_x','calibrated_y']}
        m['accepted_points']=sum(x['writer_accepted'] for x in points)
        m['dropped_points']=len(points)-m['accepted_points']
    m['warning']='Spread describes all points in this recording; stationary-position and screen-position observations must come from the operator.'
(out/'manifest.json').write_text(json.dumps(m,indent=2),encoding='utf-8')
for line in log.splitlines():
    if any(word in line for word in ['DEVICE hardware=','ARMED ','CAPTURE_STATUS','PROTOCOL_SMOKE_PASS','Error','error','FAIL:']):
        print(line,flush=True)
print('Evidence: '+str(out),flush=True)
required_marker={'smoke':'PROTOCOL_SMOKE_PASS','arm':'ARMED ','arm-detail':'ARMED ','dump':'CAPTURE_STATUS '}[a.action]
marker_ok=any(line.startswith(required_marker) for line in log.splitlines())
if code or re.search(r'(?im)^\s*(?:Error(?: \(|:)|FAIL:)',log) or not marker_ok:
    if not marker_ok:
        print('Required success marker missing: '+required_marker,file=sys.stderr)
    sys.exit(code or 1)
if a.action=='dump':
    if not status:
        sys.exit('No capture status returned')
    print('Recorded points: '+str(len(m['points'])))
    print('Observed spread: '+str(m.get('observed_spread',{})))
    if 'hold_status' in m:
        print('Center hold: '+m['hold_status'])
    elif 'target_sequence_status' in m:
        print('Target sequence: '+m['target_sequence_status'])
