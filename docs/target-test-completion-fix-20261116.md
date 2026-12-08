# Completion UI and restart fix

Operator reported one center cross and no change when touching. Before any clear/programming, captured15events, loss0, allfiveIDs0..4 bound correctly: artifacts/recovery/20261116-203224-172201-touch-dump. ControllerCOMPLETE was terminal and left the final center cross; new starts were masked. This source behavior and completedrecording explain the reportedappearance; historicalevidence is not a directcurrentstatereadback.

TheUI nowrendersone fullgreen frame07E0afterDONE and removes thecross. HeldDONE doesnotcontinuouslyredraw. Centerjoystick fallingedge restartsONLYafterDONE; controllerid/releasestate/token reset, notrecorder. A newfirsttarget waits forrealLCDbusy/readyackandfullstablepenup beforearming. Restartduringgreenrender waits forLCDready. Newpointdraw restoreswhitebackground/cross. Multiplecompletedruns are retainedseparately; restartingafterpartialrun cannot hide failure; globalgaps/loss invalidateepoch. Single-runfitter rejects multi-runinput.

Agent diagnostic_integration implementedcontroller/TB, independentlyreviewedrenderer/top/multi-runhelper and ranadversarialchecks. Manager integratedrenderer/top/host+tests. All5focusedModelSimchecks passed: controller,lcd-target-cross,wrapper-panel,legacywrapper,recorder. Fullpinmodelchecks all76800pixelsgreen withnostalecross, thenwhite/crossrestoration. Evidence20261116-204717-358678-target-completion-ui; restartunit20261116-204516-007845-target-done-restart. Pythonhelper/fittertests passed. NoADCtimingorcalibrationcoefficientchange.

Quartusbuild20261116-204717-360861 passed:2571/4608LE56%,1330registers,7680memorybits,0embedded9bitmultipliers. Slowsetupclk50+18.487ns/proc_clk+180.426ns,slowhold+0.499ns. I/Oconstraints remainincomplete; physicalLCDcolorsandoperatorflowstillneedobservation.

Programmedconfirmed0x0021340B, SHA256919895de0345802b1aab91b9ce7fa57f9d69f14d2d16b7f875c8f45d637fe1a5. Receipt20261116-205100-750792-completion-ui-program; actualJTAGsmokePASS20261116-205119-855491; normalarm20261116-205122-108590. Oldmeasurements preservedonhost beforeprogramming.

## Fresh corrected-calibration result, no refit

Targetresiduals measured-minus-fixedtarget: TL(+15,-8),TR(+11,-7),BR(+5,+5),BL(+8,+7),center(+9,-3). RMSE2D11.933px; maxaxis15px/maxradius17px; meanbias(+9.6,-1.2). Allrecordedcoordinates match theunchangedQ16model. This verifiesorientationarithmetic, notcalibrationacceptance, physicalcontactprecision ornoiseabsence. Firstdatasettraining/heldoutmetrics mustnotbe substituted for thisfreshmeasurement. Noautomaticoffsetcorrection orrefitperformed.

Userflow: touchfivecrosscenters, lifteachtime; greenmeanscomplete, centerclickrunsagain. Initialcross insetcorner, finalscreen green, notcenter+. Recorder capacity64events normallyallowsfourfull15eventruns; overflowisreported, notoverwritten. Preserveanddumpbeforemoretrials. No commit/push.
