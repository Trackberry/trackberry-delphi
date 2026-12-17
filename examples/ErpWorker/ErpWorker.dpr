{$IFDEF FPC}{$MODE DELPHIUNICODE}{$H+}{$ENDIF}
program ErpWorker;

{ A reference ERP sync worker: keeps an ERP in step with Trackberry's ERP sandbox, every case of
  the loop included (see README.md). Replace TDemoErp with your own TErp to use it for real.

    TRACKBERRY_API_TOKEN=tb_... ErpWorker --once     both polls once, then exit
    TRACKBERRY_API_TOKEN=tb_... ErpWorker            the work poll every 5 minutes, the dates
                                                     poll every 30, until Ctrl+C

  It keeps erp-worker-state.json (its own cursors) and demo-erp.json (the demo ERP's records)
  in the current directory.

  It refuses to run against a live organization: the demo ERP would mark real shipments as
  imported.

  Build it with the examples\ErpWorker folder, src, src/runtime and src/generated on the unit
  search path, for example
    fpc -MDELPHIUNICODE -Fuexamples/ErpWorker -Fusrc -Fusrc/runtime -Fusrc/generated examples/ErpWorker/ErpWorker.dpr }

{$APPTYPE CONSOLE}

uses
  {$IFDEF FPC}SysUtils{$IFDEF UNIX}, BaseUnix{$ENDIF}{$IFDEF MSWINDOWS}, Windows{$ENDIF}
  {$ELSE}System.SysUtils{$IFDEF MSWINDOWS}, Winapi.Windows{$ENDIF}{$ENDIF},
  Trackberry.Client, Trackberry.Runtime.Types,
  ErpWorker.DemoErp, ErpWorker.State, ErpWorker.Sync;

const
  StateFile = 'erp-worker-state.json';
  ErpFile = 'demo-erp.json';
  WorkEverySeconds = 5 * 60;
  DatesEverySeconds = 30 * 60;

var
  Stopping: Boolean;

{ Ctrl+C asks the loop to stop after the shipment in hand: the state is saved after every
  shipment, so nothing is lost either way. Windows (both compilers) and Free Pascal on Unix only;
  Delphi on other platforms just dies on Ctrl+C, which is as safe. }
{$IFDEF MSWINDOWS}
{$IFDEF FPC}{$PUSH}{$HINTS OFF}{$ENDIF}
function OnConsoleEvent(CtrlType: DWORD): BOOL; stdcall;
begin
  Stopping := True;
  Result := True;
end;
{$IFDEF FPC}{$POP}{$ENDIF}
{$ENDIF}
{$IFDEF FPC}{$IFDEF UNIX}
{$PUSH}{$HINTS OFF}
procedure OnSignal(Sig: LongInt); cdecl;
begin
  Stopping := True;
end;
{$POP}
{$ENDIF}{$ENDIF}

procedure CatchCtrlC;
begin
  {$IFDEF MSWINDOWS}
  SetConsoleCtrlHandler(@OnConsoleEvent, True);
  {$ENDIF}
  {$IFDEF FPC}{$IFDEF UNIX}
  fpSignal(SIGINT, SignalHandler(@OnSignal));
  fpSignal(SIGTERM, SignalHandler(@OnSignal));
  {$ENDIF}{$ENDIF}
end;

function HasFlag(const Flag: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 1 to ParamCount do
    if ParamStr(I) = Flag then
      Result := True;
end;

{ Sleeps in short steps so Ctrl+C is noticed. }
procedure Rest(Seconds: Integer);
var
  I: Integer;
begin
  for I := 1 to Seconds do
  begin
    if Stopping then
      Exit;
    Sleep(1000);
  end;
end;

{ One pass of the loop. Anything unexpected (a 400 on the list, a failed state save) is logged
  and the loop waits for the next interval; only a token problem is raised, to stop the worker. }
function SafePass(Worker: TErpWorker; Dates: Boolean): Boolean;
begin
  Result := False;
  try
    if Dates then
      Result := Worker.DatesPoll
    else
      Result := Worker.WorkPoll;
  except
    on E: ETrackberryAuthenticationError do
      raise;
    on E: ETrackberryPermissionError do
      raise;
    on E: Exception do
      WriteLn(ErrOutput, 'The pass failed, trying again at the next interval: ', E.ClassName, ': ',
        ErrorMessage(E));
  end;
end;

{ Asks whether the token is a sandbox's. False when the answer could not be had (network, 429, 5xx:
  it is logged); Sandbox says what it was otherwise. A token problem is raised. }
function CheckSandbox(Client: TTrackberryClient; out Known, Sandbox: Boolean): Boolean;
begin
  Known := False;
  Sandbox := False;
  try
    Sandbox := Client.IsSandbox;
    Known := True;
  except
    on E: Exception do
    begin
      if not IsTransient(E) then
        raise;
      WriteLn(ErrOutput, 'Could not ask Trackberry whether this is a sandbox: ', ErrorMessage(E));
    end;
  end;
  Result := Known;
end;

{ Reads the state file or the ERP file; a file that cannot be read stops the worker with a message
  that names it, instead of starting over. }
function OpenFiles(out Erp: TDemoErp; out State: TWorkerState): Boolean;
begin
  Erp := nil;
  State := nil;
  Result := False;
  try
    Erp := TDemoErp.Create(ErpFile);
  except
    on E: Exception do
    begin
      WriteLn(ErrOutput, 'Cannot read ', ErpFile, ' (', ErrorMessage(E), '). Fix or move the file; ',
        'deleting it forgets the records of shipments that were already exported.');
      Exit;
    end;
  end;
  try
    State := TWorkerState.Create(StateFile);
  except
    on E: Exception do
    begin
      WriteLn(ErrOutput, 'Cannot read ', StateFile, ' (', ErrorMessage(E), '). Fix or delete the file: ',
        'the worker starts over and finds the records the ERP already has.');
      Erp.Free;
      Erp := nil;
      Exit;
    end;
  end;
  Result := True;
end;

{ Returns the exit code. }
function Run(Once: Boolean): Integer;
var
  Client: TTrackberryClient;
  Erp: TDemoErp;
  State: TWorkerState;
  Clock: TClock;
  Worker: TErpWorker;
  Known, Sandbox, WorkOk, DatesOk: Boolean;
  NextDates: TDateTime;
begin
  Result := 0;
  Client := TTrackberryClient.Create('');  // '' reads TRACKBERRY_API_TOKEN
  try
    if not Once then
      CatchCtrlC;
    // The guard comes first: the demo ERP would mark real shipments as imported.
    while not CheckSandbox(Client, Known, Sandbox) do
    begin
      if Once then
      begin
        WriteLn(ErrOutput, 'Giving up: run again later.');
        Result := 1;
        Exit;
      end;
      Rest(WorkEverySeconds);
      if Stopping then
        Exit;
    end;
    if not Sandbox then
    begin
      WriteLn(ErrOutput, 'This token belongs to a live organization. The demo ERP would mark real ' +
        'shipments as imported, so the worker only runs against a sandbox.');
      Result := 1;
      Exit;
    end;
    if not OpenFiles(Erp, State) then
    begin
      Result := 1;
      Exit;
    end;
    Clock := TClock.Create;
    Worker := TErpWorker.Create(Client, Erp, State, Clock);
    try
      if Once then
      begin
        // Both passes always run. Exit code 1 when one was cut short or a shipment failed.
        WorkOk := SafePass(Worker, False);
        DatesOk := SafePass(Worker, True);
        if not (WorkOk and DatesOk) then
          Result := 1;
        Exit;
      end;
      NextDates := Clock.Now;
      while not Stopping do
      begin
        SafePass(Worker, False);
        if (not Stopping) and (Clock.Now >= NextDates) then
        begin
          SafePass(Worker, True);
          NextDates := Clock.Now + DatesEverySeconds / (24 * 60 * 60);
        end;
        Rest(WorkEverySeconds);
      end;
      WriteLn('Stopped.');
    finally
      Worker.Free;
      Clock.Free;
      State.Free;
      Erp.Free;
    end;
  finally
    Client.Free;
  end;
end;

begin
  try
    if GetEnvironmentVariable('TRACKBERRY_API_TOKEN') = '' then
    begin
      WriteLn(ErrOutput, 'Set TRACKBERRY_API_TOKEN to the API token of an ERP sandbox organization.');
      ExitCode := 1;
    end
    else
      ExitCode := Run(HasFlag('--once'));
  except
    on E: ETrackberryAuthenticationError do
    begin
      WriteLn(ErrOutput, 'The token was refused (', E.ErrorMessage, ', request ', E.RequestId,
        '). Retrying cannot fix a token: check TRACKBERRY_API_TOKEN.');
      ExitCode := 1;
    end;
    on E: ETrackberryPermissionError do
    begin
      WriteLn(ErrOutput, 'The token may not do this (', E.ErrorMessage, ', request ', E.RequestId,
        '). It needs the write scope.');
      ExitCode := 1;
    end;
    on E: ETrackberryError do
    begin
      WriteLn(ErrOutput, DescribeApiError(E));
      ExitCode := 1;
    end;
    on E: Exception do
    begin
      WriteLn(ErrOutput, E.ClassName, ': ', ErrorMessage(E));
      ExitCode := 1;
    end;
  end;
end.
