# Fixed-target touch test

User requested a visible point to press, replacing target-free manual tapping.

The board test displays a black 29-pixel cross on white. Fixed logical centers, in order: (32,32), (287,32), (287,207), (32,207), (160,120). The cross center and target ID come from a fixed controller, never measured/calibrated touch coordinates. LCD stream addressing remains the independently tested ILI9325 mapping.

Only after the full frame finishes and real IRQ has been continuously high for100ms is the target armed. A qualified raw-publication token and its following calibrated point complete one target; lifting during the pipeline must not discard that point. The controller waits another continuous100ms pen release before advancing. Five targets complete once; all four active-low LEDs turn on. Reset starts again at target0, and also clears recorder evidence.

Use `python tools\touch_capture.py arm`, not arm-detail, for a five-target pass. Metadata kind5 records ID/expectedXY at the acquisition start; normalraw/point records follow. This uses15records for5targets and omits IRQchatter/per-conversion detail. Host requires contiguous metadata IDs0..4, associated raw/point sequence+tick and zero loss. Missing/partial/unbound data do not establish complete test evidence.

Touch the CENTER of the displayedcross once, then lift. Wait about half a second after a newcross appears before touching. Target changes depend on release, not coordinate accuracy: inaccurate readings are retained to measure residuals. If a press is too early it does not advance. After five targets and all fourLEDs on, dump. The resulting target-analysis.json reports target-minus-measurement association and measured-minus-target residuals using current calibration. No new coefficients are fitted or activated.

Measured touches do not draw the LCD in this mode, so writer_accepted=0 is intentional; it is not a lost measurement. Optional held-batch code remains tested but board DIAGNOSTIC_BATCHES=1 for this test. Input jitter, first-contact settling, physical target placement, calibration and integratedML remain separate validation questions.

Implementation status: simulation/build evidence and exact programming receipt will be added at the final checkpoint. Do not infer that a source change is already loaded.


## Loaded checkpoint

Programmed volatileSOF confirmed0x00315C7A, SHA256f9a18a8d6bad06c2606f9efc95c54a1b3bc62470660d2c189fdd379618d3edac. Receipt: artifacts/recovery/20261115-150515-555251-fixed-target-program. PhysicalJTAGsmokePASS20261115-150522-394731; recorderarmednormalmode20261115-150528-498558. Boardtargettestenabled, DIAGNOSTIC_BATCHES=1. Userphysicalfivepointpass remainsPENDING.

Quartus13.0.1 fullbuildPASS20261115-150353-861227:3944/4608LE86%,1326registers,7680memorybits; slowsetupclk50+18.503ns/proc_clk+52.581ns,slowhold+0.499ns. ExternalI/O constraints remainincomplete, notphysicalpin-timing signoff.

Controllerandrendererimplementedbydatasheet_checkagent; hosttargethelper/tests andindependentreviewbydiagnostic_integrationagent. Reviewfound two real races beforeprogramming: singlehighIRQarming duringrender, and losinglegitshorttouchbetweenraw/calibratedpublication. CorrectedwithNconsecutivehigharming andrawpublicationtoken; independentre-review foundnoremainingblocker. Targetunit/controller testsandtargetwrapperpass.

Baseline17suite run initiallyhad16successfuloracles andtargetwrapperresetLEDfailure; resetLEDbehaviorpreserved, thenfourfocusedcorrectiveruns allpassed(controller, targetwrapper, legacywrapper, recorder). Rendererpassedall76800mappingoracle andfive29pixelcrosslocationswithactualGRAMscoreboard. HostactualTCLmockpassed21columns, defaultmodekind5, invalidkind/reservedbits/targetID/loss rejection. Pythonanalyzer testspassedfivebindings, partial/unbound/loss/sequence/reset/mismatchcases andnofit. Exactevidence paths retainedin touch-diagnostic-status-20261115.json. No commits, pushes or calibrationupdates.
