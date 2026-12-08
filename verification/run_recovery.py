"""Isolated, hashed ModelSim recovery regression; never programs hardware."""
import argparse
import datetime
import hashlib
import json
import pathlib
import re
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
SIM = pathlib.Path(r'D:\Program\altera\13.0sp1\modelsim_ase\win32aloem')
DEFAULT = ['reader', 'calibration', 'lcd-full', 'reader-release',
           'reader-release-irq', 'reader-sync-safe', 'capture',
           'reader-sync-bound', 'trace', 'wrapper', 'reader-release-qualified', 'reader-poison-padding', 'reader-hold-diagnostic', 'wrapper-hold-diagnostic','target-controller','lcd-target-cross','wrapper-target','calibration-panel','wrapper-panel','target-center-hold','wrapper-center-hold']
ALLOWED = {
    'target-center-hold': ('touch_target_test_tb', ['-gHOLD_CENTER_TEST=1']),
    'wrapper-center-hold': ('cyclone2_lcd_ml_hw_tb', ['-gCHECK_HOLD_CENTER=1','-gCHECK_PANEL_CALIBRATION=1']),
    'calibration-panel': ('xpt2046_calibrator_tb', ['-gPANEL_CALIBRATION=1']),
    'wrapper-panel': ('cyclone2_lcd_ml_hw_tb', ['-gCHECK_TARGET_TEST=1','-gCHECK_PANEL_CALIBRATION=1']),
    'target-controller': ('touch_target_test_tb', []),
    'lcd-target-cross': ('lcd_live_writer_tb', ['-gFULL_FRAME=1','-gTARGET_CROSS_TEST=1']),
    'wrapper-target': ('cyclone2_lcd_ml_hw_tb', ['-gCHECK_TARGET_TEST=1']),
    'reader-hold-diagnostic': ('xpt2046_reader_tb', ['-gCHECK_HOLD_DIAGNOSTIC=1','-gRELEASE_CYCLES=5','-gSPI_DIV=4']),
    'wrapper-hold-diagnostic': ('cyclone2_lcd_ml_hw_tb', ['-gCHECK_HOLD_DIAGNOSTIC=1']),
    'reader-poison-padding': ('xpt2046_reader_tb', ['-gPOISON_PADDING=1','-gSPI_DIV=4']),
    'reader-release-qualified': ('xpt2046_reader_tb', ['-gCHECK_IRQ_RETRIGGER=1','-gRELEASE_CYCLES=5','-gSPI_DIV=4']),
    'reader-retrigger': ('xpt2046_reader_tb', ['-gCHECK_IRQ_RETRIGGER=1', '-gSPI_DIV=4']),
    'capture': ('touch_capture_top_tb', []),
    'trace': ('touch_event_capture_tb', []),
    'wrapper': ('cyclone2_lcd_ml_hw_tb', []),
    'reader-release-irq': ('xpt2046_reader_tb', ['-gCHECK_EARLY_RELEASE=1', '-gMODEL_PENIRQ=1']),
    'reader-sync': ('xpt2046_reader_tb', ['-gUSE_MISO_SYNC=1', '-gDOUT_DELAY_NS=200']),
    # Preserve aggregate-value failing oracle while checking conversion pulses/ordinals.
    'reader-sync-bound': ('xpt2046_reader_tb', ['-gUSE_MISO_SYNC=1', '-gDOUT_DELAY_NS=200', '-gCHECK_CONVERSION_DATA=0']),
    'reader-sync-safe': ('xpt2046_reader_tb', ['-gUSE_MISO_SYNC=1', '-gDOUT_DELAY_NS=200', '-gSPI_DIV=4']),
    'reader': ('xpt2046_reader_tb', []),
    'reader-release': ('xpt2046_reader_tb', ['-gCHECK_EARLY_RELEASE=1']),
    'calibration': ('xpt2046_calibrator_tb', []),
    'lcd': ('lcd_live_writer_tb', []),
    'lcd-full': ('lcd_live_writer_tb', ['-gFULL_FRAME=1']),
}
p = argparse.ArgumentParser(description=__doc__)
p.add_argument('--phase', default='check')
p.add_argument('--suite', nargs='+', choices=sorted(ALLOWED), default=DEFAULT)
a = p.parse_args()
if not re.fullmatch(r'[A-Za-z0-9_-]+', a.phase):
    p.error('Invalid phase label')
stamp = datetime.datetime.now().strftime('%Y%m%d-%H%M%S-%f')
out = ROOT / 'artifacts' / 'recovery' / (stamp + '-' + a.phase)
out.mkdir(parents=True, exist_ok=False)
summary = {'phase': a.phase, 'timestamp': stamp, 'seed': 'directed / no random seed',
           'results': {}, 'sources': {}, 'commands': [], 'compile_passed': False,
           'waveform_window': 'first 500 us; wrapper-points.csv records every wrapper point'}


def save():
    (out / 'summary.json').write_text(json.dumps(summary, indent=2), encoding='utf-8')


def snapshot(name, source=None):
    source = source or ROOT / name
    content = source.read_bytes()
    summary['sources'][name] = hashlib.sha256(content).hexdigest()
    dest = out / 'source' / name
    dest.parent.mkdir(parents=True, exist_ok=True)
    dest.write_bytes(content)
    return str(dest)


def run(name, cmd, timeout=180):
    summary['commands'].append(cmd)
    save()
    try:
        r = subprocess.run(cmd, cwd=out, stdout=subprocess.PIPE,
                           stderr=subprocess.STDOUT, text=True, timeout=timeout)
        code, log = r.returncode, r.stdout
    except subprocess.TimeoutExpired as e:
        partial = e.stdout or ''
        log = (partial.decode(errors='replace') if isinstance(partial, bytes) else partial)
        code, log = 124, log + '\nFAIL: process timeout\n'
    (out / (name + '.log')).write_text(log, encoding='utf-8')
    return code, log


sources = ['rtl/xpt2046_reader.sv', 'rtl/xpt2046_calibrator.sv', 'rtl/lcd_live_writer.sv',
           'verification/xpt2046_reader_tb.sv', 'verification/xpt2046_calibrator_tb.sv',
           'verification/lcd_live_writer_tb.sv', 'rtl/touch_frame_adapter.sv',
           'rtl/touch_capture_top.sv', 'verification/touch_capture_top_tb.sv',
           'rtl/touch_event_capture.sv', 'verification/touch_event_capture_tb.sv','rtl/touch_target_test.sv','verification/touch_target_test_tb.sv']
compile_files = []
if any(ALLOWED[suite][0] == 'cyclone2_lcd_ml_hw_tb' for suite in a.suite):
    vendor = SIM.parent / 'altera' / 'verilog' / 'src' / 'altera_mf.v'
    compile_files.append(snapshot('vendor/altera_mf.v', vendor))
    sources += ['rtl/touch_jtag_probe.sv', 'rtl/experiments/ml_inference_scanpipe.sv',
                'rtl/experiments/touch_ml_scanpipe_top.sv',
                'rtl/cyclone2_lcd_ml_hw.sv', 'verification/cyclone2_lcd_ml_hw_tb.sv']
    for name in ['weights_l1.mif', 'weights_l2.mif', 'bias_l1.mif', 'bias_l2.mif']:
        snapshot('artifacts/' + name)
compile_files += [snapshot(name) for name in sources]
snapshot('verification/run_recovery.py')
save()
for exe in ['vsim', 'vlog']:
    code, log = run(exe + '-version', [str(SIM / (exe + '.exe')), '-version'])
    summary[exe + '_version'] = log.strip()
    if code:
        save()
        sys.exit('Tool version command failed: ' + str(out))
code, log = run('vlib', [str(SIM / 'vlib.exe'), 'work'])
if code:
    save()
    sys.exit('vlib failed: ' + str(out))
# Compile exactly the saved bytes, even if another process edits the working tree.
code, log = run('compile', [str(SIM / 'vlog.exe'), '-sv', '-work', 'work', *compile_files])
summary['compile_passed'] = code == 0 and '** Error' not in log
save()
if not summary['compile_passed']:
    sys.exit('Compile failed: ' + str(out))
for suite in a.suite:
    top, params = ALLOWED[suite]
    wave = ['clk', 'reset_n', 'passed']
    if top == 'touch_target_test_tb':
        wave = ['clk','reset_n','passed','lcd_ready','point_valid','irq_n','target_id','target_x','target_y','draw_valid','target_active','done']
    elif top == 'touch_event_capture_tb':
        wave += ['command_async','response','sample_valid','point_valid','raw_x','raw_y','point_x','point_y']
    elif top == 'lcd_live_writer_tb':
        wave += ['point_valid', 'point_x', 'point_y', 'lcd_data', 'lcd_cs_n', 'lcd_rs', 'lcd_wr_n', 'ready']
    elif top == 'xpt2046_reader_tb':
        wave += ['touch_irq_n', 'touch_miso', 'touch_cs_n', 'touch_sclk', 'touch_mosi', 'busy', 'sample_valid', 'raw_x', 'raw_y', 'conversion_valid', 'conversion_adc', 'conversion_ordinal']
    elif top == 'touch_capture_top_tb':
        wave += ['touch_irq_n', 'sample_valid_debug', 'raw_x_debug', 'raw_y_debug', 'point_valid_debug', 'point_x_debug', 'point_y_debug', 'input_frame_valid', 'input_pixel_index', 'input_pixel', 'stream_done']
    elif top == 'cyclone2_lcd_ml_hw_tb':
        wave = ['clk50', 'reset_n', 'passed', 'touch_irq_n', 'touch_miso', 'touch_cs_n', 'touch_sclk', 'touch_mosi', 'led',
                'dut/proc_clk', 'dut/point_valid', 'dut/point_x', 'dut/point_y', 'dut/lcd_point_valid', 'dut/lcd_ready',
                'dut/pipeline/touch_path/raw_x_debug', 'dut/pipeline/touch_path/raw_y_debug']
    else:
        wave += ['sample_valid', 'raw_x', 'raw_y', 'point_valid', 'point_x', 'point_y']
    script = 'onerror {quit -code 1}\n'
    script += f'onbreak {{if {{[examine -radix unsigned /{top}/passed] == 1}} {{quit -code 0}} else {{quit -code 1}}}}\n'
    script += 'vsim -onfinish stop -t 1ps ' + ' '.join(params) + f' work.{top}\n'
    script += 'log ' + ' '.join('/' + top + '/' + v for v in wave) + '\n'
    script += 'run 500 us\nnolog -all\nrun -all\n'
    script += f'if {{[examine -radix unsigned /{top}/passed] != 1}} {{quit -code 1}}\nquit -code 0\n'
    do = out / (suite + '.do')
    do.write_text(script)
    code, log = run(suite, [str(SIM / 'vsim.exe'), '-c', '-wlf', suite + '.wlf', '-do', do.name],
                    timeout=300 if suite.startswith('wrapper') else 180)
    negative = suite == 'reader-sync-bound'
    if negative:
        ok = code not in (0, 124) and bool(re.search(r'Fatal: Pattern 0 got .* expected \(1540,1793\)', log))
        label = 'EXPECTED FAILURE OBSERVED' if ok else 'FAIL'
    else:
        ok = code == 0 and 'PASS:' in log and not re.search(r'FAIL:|\*\* (?:Fatal|Error)|Unable to read.*(?:mif|hex)', log, re.I)
        label = 'PASS' if ok else 'FAIL'
    summary['results'][suite] = {'passed': ok, 'expected_failure': negative, 'returncode': code,
                                'log': suite + '.log', 'waveform': suite + '.wlf'}
    if suite.startswith('wrapper'):
        summary['results'][suite]['points_csv'] = 'wrapper-points.csv'
    save()
    print(suite + ': ' + label, flush=True)
    for line in log.splitlines():
        if any(word in line for word in ['PASS:', 'FAIL:', '** Fatal', 'LCD frame:', 'Wrapper point:']):
            print(line, flush=True)
print('Evidence: ' + str(out), flush=True)
sys.exit(0 if all(v['passed'] for v in summary['results'].values()) else 1)
