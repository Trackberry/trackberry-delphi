{$IFDEF FPC}{$MODE DELPHIUNICODE}{$H+}{$ENDIF}
unit TestHarness;

{ Minimal assertion harness shared by all test units (no fpcunit/DUnit, so it
  builds with both compilers). }

interface

uses
  {$IFDEF FPC}SysUtils{$ELSE}System.SysUtils{$ENDIF}, Trackberry.Runtime.Types;

procedure BeginTest(const Name: string);
procedure Check(Condition: Boolean; const Msg: string);
procedure CheckEqualStr(const Expected, Actual, Msg: string);
procedure CheckEqualInt(Expected, Actual: Int64; const Msg: string);
procedure CheckEqualFloat(Expected, Actual: Double; const Msg: string);
{ Calls Proc and checks that it raises an exception of class ExpectedClass. }
type
  TTestProc = procedure;
procedure CheckRaises(ExpectedClass: ExceptClass; Proc: TTestProc; const Msg: string);
{ Starts a test and runs it; an unexpected exception counts as a failure. }
procedure RunTest(const Name: string; Proc: TTestProc);
procedure Skip(const Msg: string);
function FailureCount: Integer;
function AssertionCount: Integer;
function TestCount: Integer;
function SkipCount: Integer;
procedure PrintSummary;
{ Returns the process exit code. }
function ExitCodeForRun: Integer;

implementation

var
  GTest: string;
  GAssertions, GFailures, GTests, GSkips: Integer;

procedure BeginTest(const Name: string);
begin
  GTest := Name;
  Inc(GTests);
end;

procedure Fail(const Msg, Detail: string);
begin
  Inc(GFailures);
  WriteLn('FAIL [', GTest, '] ', Msg, Detail);
end;

procedure Check(Condition: Boolean; const Msg: string);
begin
  Inc(GAssertions);
  if not Condition then
    Fail(Msg, '');
end;

procedure CheckEqualStr(const Expected, Actual, Msg: string);
begin
  Inc(GAssertions);
  if Expected <> Actual then
    Fail(Msg, ' (expected "' + Expected + '", got "' + Actual + '")');
end;

procedure CheckEqualInt(Expected, Actual: Int64; const Msg: string);
begin
  Inc(GAssertions);
  if Expected <> Actual then
    Fail(Msg, ' (expected ' + Int64ToText(Expected) + ', got ' + Int64ToText(Actual) + ')');
end;

procedure CheckEqualFloat(Expected, Actual: Double; const Msg: string);
begin
  Inc(GAssertions);
  if Abs(Expected - Actual) > 1e-9 * (1 + Abs(Expected)) then
    Fail(Msg, ' (expected ' + DoubleToText(Expected) + ', got ' + DoubleToText(Actual) + ')');
end;

procedure CheckRaises(ExpectedClass: ExceptClass; Proc: TTestProc; const Msg: string);
var
  Raised: Boolean;
begin
  Inc(GAssertions);
  Raised := False;
  try
    Proc;
  except
    on E: Exception do
    begin
      Raised := E is ExpectedClass;
      if not Raised then
      begin
        Fail(Msg, ' (raised ' + string(E.ClassName) + ': ' + ErrorMessage(E) + ')');
        Exit;
      end;
    end;
  end;
  if not Raised then
    Fail(Msg, ' (nothing raised)');
end;

procedure RunTest(const Name: string; Proc: TTestProc);
begin
  BeginTest(Name);
  try
    Proc;
  except
    on E: Exception do
      Fail('unexpected exception ', string(E.ClassName) + ': ' + ErrorMessage(E));
  end;
end;

procedure Skip(const Msg: string);
begin
  Inc(GSkips);
  WriteLn('SKIP [', GTest, '] ', Msg);
end;

function FailureCount: Integer;
begin
  Result := GFailures;
end;

function AssertionCount: Integer;
begin
  Result := GAssertions;
end;

function TestCount: Integer;
begin
  Result := GTests;
end;

function SkipCount: Integer;
begin
  Result := GSkips;
end;

procedure PrintSummary;
begin
  WriteLn(Format('%d tests, %d assertions, %d failed, %d skipped',
    [GTests, GAssertions, GFailures, GSkips]));
end;

function ExitCodeForRun: Integer;
begin
  if GFailures > 0 then
    Result := 1
  else
    Result := 0;
end;

end.
