"""Full Quartus diagnostic build from an isolated, hashed source snapshot. Never programs hardware."""
import datetime,hashlib,json,pathlib,re,subprocess,sys
ROOT=pathlib.Path(__file__).resolve().parents[1]
OUT=ROOT/'artifacts'/'recovery'/(datetime.datetime.now().strftime('%Y%m%d-%H%M%S-%f')+'-quartus')
Q=pathlib.Path(r'D:\Program\altera\13.0sp1\quartus\bin64\quartus_sh.exe')
qsf=ROOT/'rtl'/'cyclone2_lcd_ml_hw.qsf'
files=['rtl/cyclone2_lcd_ml_hw.qsf','rtl/cyclone2_lcd_ml_hw.qpf']
for line in qsf.read_text().splitlines():
    m=re.match(r'set_global_assignment -name (?:SYSTEMVERILOG_FILE|SDC_FILE|MIF_FILE) (.+)',line)
    if m:
        src=(qsf.parent/m[1].strip('"')).resolve()
        files.append(src.relative_to(ROOT).as_posix())
manifest={'files':{},'programmed':False,'purpose':'full-resolution passive JTAG diagnostic; ML and physical behavior remain unverified'}
for name in files:
    src=ROOT/name;dst=OUT/'source'/name;dst.parent.mkdir(parents=True,exist_ok=True)
    content=src.read_bytes()
    dst.write_bytes(content);manifest['files'][name]=hashlib.sha256(content).hexdigest()
cmd=[str(Q),'--flow','compile','cyclone2_lcd_ml_hw']
manifest['command']=cmd
manifest['cwd']=str(OUT/'source'/'rtl')
print('Quartus evidence: '+str(OUT),flush=True)
ver=subprocess.run([str(Q),'--version'],stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True)
manifest['tool_version']=ver.stdout.strip()
(OUT/'quartus-version.log').write_text(ver.stdout)
(OUT/'manifest.json').write_text(json.dumps(manifest,indent=2))
with (OUT/'quartus-build.log').open('w') as log:
    try: code=subprocess.run(cmd,cwd=manifest['cwd'],stdout=log,stderr=subprocess.STDOUT,timeout=600).returncode
    except subprocess.TimeoutExpired: code=124
manifest['returncode']=code
(OUT/'manifest.json').write_text(json.dumps(manifest,indent=2))
print('Quartus '+('PASS' if code==0 else 'FAIL')+' exit='+str(code),flush=True)
print('Reports: '+str(OUT/'source'/'rtl'/'output_files_hw'),flush=True)
sys.exit(code)
