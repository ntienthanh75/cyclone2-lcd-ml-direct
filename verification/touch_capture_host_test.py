"""Offline tests of actual Tcl host procedures using a simulated transport; no JTAG."""
import csv,datetime,hashlib,json,tkinter
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]
OUT=ROOT/'artifacts/recovery'/(datetime.datetime.now().strftime('%Y%m%d-%H%M%S-%f')+'-capture-host-offline')
OUT.mkdir(parents=True)
content=(ROOT/'tools/touch_capture.tcl').read_bytes()
(OUT/'touch_capture.tcl').write_bytes(content)
t= tkinter.Tcl()
t.eval('package provide ::quartus::insystem_source_probe 1.0')
t.eval(content.decode().split('if {[llength $argv]!=2}')[0])
t.eval('set instance 0')
class Transport:
    source=0;ack=0;response=0;capability=1;lost=0
    records=[]
    def bits(self,n):return format(n,'0160b')
    def header(self):
        return ((0xd612<<112)|(len(self.records)<<80)|(123456<<48)|(self.lost<<16)|
                (len(self.records)<<9)|(int(len(self.records)==64)<<2)|2|self.capability)
    def write(self,*args):
        self.source=int(args[args.index('-value')+1],2)
        token=(self.source>>7)&1
        if token==self.ack:return ''
        header=bool(self.source&0x300);addr=(self.source>>1)&63
        invalid=not(self.source&1) or (not header and addr>=len(self.records))
        if self.source&0x100 and self.source&1:self.records=[];self.lost=0
        payload=0 if invalid else (self.header() if header else self.records[addr])
        env=((0x4c43<<16)|(1<<12)|(int(invalid)<<11)|(int(bool(self.lost))<<10)|
             (len(self.records)<<3)|(int(bool(self.source&1))<<2)|(int(header)<<1)|token)
        self.response=(env<<128)|payload;self.ack=token
        return ''
m=Transport()
t.createcommand('read_source_data',lambda *args: format(m.source,'016b'))
t.createcommand('write_source_data',m.write)
t.createcommand('read_probe_data',lambda *args:m.bits(m.response))
def run(action,name):t.call('run_action',action,str(OUT/name))
def event(kind,seq,payload):return (0xd610|kind)<<112|seq<<80|(100+seq)<<48|payload
# Old image must refuse detail mode, while ordinary arm remains available.
m.capability=0
try:run('arm-detail','unused-old.csv')
except tkinter.TclError as e:assert 'lacks per-conversion' in str(e)
else:raise AssertionError('Old capability accepted detail capture')
run('arm','unused-legacy.csv');assert m.source&1024==0
m.capability=1
run('arm-detail','unused-new.csv');assert m.source&1025==1024
adcs=[1,4095,17,3001,2048,77,4095,0]
m.records=[event(3,i,(adc<<36)|(i<<24)|7) for i,adc in enumerate(adcs)]
raw=(1540<<36)|(1793<<24)
m.records += [event(0,8,raw|1),event(1,9,raw|(159<<15)|(119<<6)|0x3d),event(4,10,0xb)]
run('dump','complete.csv')
assert m.source&1025==1025,'Dump lost modebit or freeze'
with (OUT/'complete.csv').open(newline='') as f:rows=list(csv.DictReader(f))
assert len(rows)==11 and all(len(row)==21 for row in rows)
assert [int(row['conversion_adc']) for row in rows[:8]]==adcs
assert [int(row['conversion_index']) for row in rows[:8]]==list(range(8))
assert rows[8]['conversion_adc']=='' and rows[8]['raw_x']=='1540'
assert rows[9]['writer_accepted']=='1' and rows[9]['conversion_index']==''
assert rows[10]['kind']=='4' and rows[10]['raw_x']=='' and rows[10]['reader_busy']=='0'
# Default recording mode must decode target context bound to raw and point.
run('arm','unused-target.csv');assert m.source&1024==0
m.records=[event(5,0,(3<<24)|(32<<15)|(207<<6)|1),
           event(0,1,raw|1),event(1,2,raw|(121<<15)|(159<<6)|0x29)]
run('dump','target.csv')
with (OUT/'target.csv').open(newline='') as f:target_rows=list(csv.DictReader(f))
assert target_rows[0]['target_id']=='3' and target_rows[0]['target_x']=='32' and target_rows[0]['target_y']=='207'
assert target_rows[0]['irq_n']=='' and target_rows[0]['raw_x']==''
assert target_rows[1]['target_id']=='' and target_rows[2]['writer_accepted']=='0'
# Actual Tcl decoder must reject unsupported kind and corrupted diagnostic bits.
for name,record,expected in [
    ('unknown.csv',event(6,0,0),'kind/sequence'),
    ('reserved.csv',event(3,0,1<<4),'reserved bits'),
    ('irq-payload.csv',event(4,0,1<<36),'conversion payload'),
    ('target-reserved.csv',event(5,0,1<<27),'reserved'),
    ('target-id.csv',event(5,0,7<<24),'target')]:
    m.records=[record]
    try:run('dump',name)
    except tkinter.TclError as e:assert expected.lower() in str(e).lower(),(expected,str(e))
    else:raise AssertionError('Invalid record accepted: '+name)
m.records=[event(3,0,7)];m.lost=1
try:run('dump','lost.csv')
except tkinter.TclError as e:assert 'lost events' in str(e)
else:raise AssertionError('Lost events not rejected')
assert (OUT/'lost.csv').exists(),'Loss evidence was discarded'
result={'passed':True,'hardware_access':False,'tcl_version':t.eval('info patchlevel'),
        'host_sha256':hashlib.sha256(content).hexdigest(),
        'checks':['old-image detail refusal','legacy arm','detail mode retained during dump',
                  'actual Tcl CSV decode','unknown kind','reserved bits','IRQ payload','loss refusal retaining CSV']}
(OUT/'summary.json').write_text(json.dumps(result,indent=2))
print('PASS: offline actual-Tcl capability, mode, CSV and invalid/loss handling')
print('Evidence: '+str(OUT))
