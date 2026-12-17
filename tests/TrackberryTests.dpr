{$IFDEF FPC}{$MODE DELPHIUNICODE}{$H+}{$ENDIF}
program TrackberryTests;

{$APPTYPE CONSOLE}

uses
  {$IFDEF FPC}SysUtils{$ELSE}System.SysUtils{$ENDIF},
  TestHarness,
  TestTrackberryClient,
  TestPaging,
  TestWebhooks,
  TestErpSync,
  TestErpWorker,
  TestSmoke;

begin
{$IFDEF FPC}
  // TRACKBERRY_TEST_CP=1252 simulates a Windows system code page: an AnsiString on the way
  // would turn non-ANSI characters into '?'.
  if GetEnvironmentVariable('TRACKBERRY_TEST_CP') = '1252' then
    DefaultSystemCodePage := 1252;
{$ENDIF}
  RunClientTests;
  RunPagingTests;
  RunWebhookTests;
  RunErpSyncTests;
  RunErpWorkerTests;
  RunSmokeTests;
  PrintSummary;
  // not Halt: with a code page switched at run time, FPC's Halt path leaves one heap block
  // behind (an RTL artifact heaptrc would report)
  ExitCode := ExitCodeForRun;
end.
