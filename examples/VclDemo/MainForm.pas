unit MainForm;

{ The main window of the VCL demo: an API token box, a "Load shipments" button, a list of
  shipments (reference, status, ETA in UTC) and a status bar for errors.

  The call to the API runs on a worker thread (TThread.CreateAnonymousThread); the result
  goes back to the window with TThread.Queue. The worker never touches a control. Closing the
  window while a call is running is safe: the window marks a shared state object as cancelled,
  and the queued hand-back looks at it before it touches the (by then destroyed) form. The
  call itself cannot be interrupted, so it ends on its own at the latest after the timeout set
  in FetchShipments. }

interface

uses
  System.SysUtils, System.Classes, Vcl.Controls, Vcl.Forms, Vcl.StdCtrls, Vcl.ComCtrls,
  Vcl.ExtCtrls;

type
  { What the list shows for one shipment. Plain strings, so they can cross threads. }
  TShipmentRow = record
    Reference: string;
    Status: string;
    Eta: string;
  end;
  TShipmentRows = TArray<TShipmentRow>;

  { Shared between the window and the worker: set when the window is closed. Only the main
    thread reads or writes it. }
  ILoadState = interface
    function GetCancelled: Boolean;
    procedure Cancel;
    property Cancelled: Boolean read GetCancelled;
  end;

  TFormMain = class(TForm)
    pnlTop: TPanel;
    lblToken: TLabel;
    edToken: TEdit;
    btnLoad: TButton;
    lvShipments: TListView;
    sbStatus: TStatusBar;
    procedure FormDestroy(Sender: TObject);
    procedure btnLoadClick(Sender: TObject);
  private
    FState: ILoadState;
    FLoading: Boolean;
    procedure SetBusy(Busy: Boolean);
    procedure ShowResult(const Rows: TShipmentRows; const ErrorText: string);
  end;

var
  FormMain: TFormMain;

implementation

{$R *.dfm}

uses
  Trackberry.Runtime.Http, Trackberry.Client, Trackberry.Models, Trackberry.Api.Shipments;

type
  TLoadState = class(TInterfacedObject, ILoadState)
  private
    FCancelled: Boolean;
  public
    function GetCancelled: Boolean;
    procedure Cancel;
  end;

function TLoadState.GetCancelled: Boolean;
begin
  Result := FCancelled;
end;

procedure TLoadState.Cancel;
begin
  FCancelled := True;
end;

{ Runs on the worker thread: no VCL in here. An empty token reads TRACKBERRY_API_TOKEN. }
function FetchShipments(const Token: string): TShipmentRows;
var
  Options: TTrackberryOptions;
  Client: TTrackberryClient;
  Params: TListShipmentsParams;
  Page: TListShipmentsResponse;
  Shipment: TShipment;
  I: Integer;
begin
  Result := nil;
  Options := TTrackberryOptions.Create;
  try
    Options.ApiToken := Token;
    Options.TimeoutMs := 15000;
    Options.MaxRetries := 1;
    Client := TTrackberryClient.CreateWithOptions(Options);
  finally
    Options.Free;
  end;
  try
    Params := TListShipmentsParams.Create;
    try
      Params.Limit := 50;
      Page := Client.Shipments.ListShipments(Params);
      try
        SetLength(Result, Page.Data.Count);
        for I := 0 to Page.Data.Count - 1 do
        begin
          Shipment := Page.Data[I];
          Result[I].Reference := Shipment.Reference;
          if Result[I].Reference = '' then
            Result[I].Reference := Shipment.Id;
          // the raw text keeps a status this SDK version does not know yet
          Result[I].Status := Shipment.StatusText;
          if Shipment.EtaIsValid then
            Result[I].Eta := FormatDateTime('yyyy-mm-dd hh:nn', Shipment.Eta)
          else
            Result[I].Eta := Shipment.EtaText;
        end;
      finally
        Page.Free;
      end;
    finally
      Params.Free;
    end;
  finally
    Client.Free;
  end;
end;

{ A sentence for the status bar. The token is never part of an exception message. }
function DescribeError(E: Exception): string;
begin
  if E is ETrackberryError then
    Result := Format('The API answered %d: %s', [ETrackberryError(E).StatusCode,
      ETrackberryError(E).ErrorMessage])
  else if E is EHttpTransportError then
    Result := 'Could not reach the API: ' + E.Message
  else
    Result := E.Message;
end;

procedure TFormMain.btnLoadClick(Sender: TObject);
var
  Token: string;
  State: ILoadState;
begin
  if FLoading then
    Exit;
  if FState = nil then
    FState := TLoadState.Create;
  State := FState;
  Token := Trim(edToken.Text);
  SetBusy(True);
  TThread.CreateAnonymousThread(
    procedure
    var
      Rows: TShipmentRows;
      ErrorText: string;
    begin
      Rows := nil;
      ErrorText := '';
      try
        Rows := FetchShipments(Token);
      except
        on E: Exception do
          ErrorText := DescribeError(E);
      end;
      TThread.Queue(nil,
        procedure
        begin
          // the window may be gone: do not touch it then
          if State.Cancelled then
            Exit;
          ShowResult(Rows, ErrorText);
        end);
    end).Start;
end;

procedure TFormMain.SetBusy(Busy: Boolean);
begin
  FLoading := Busy;
  btnLoad.Enabled := not Busy;
  if Busy then
    sbStatus.SimpleText := 'Loading shipments...';
end;

procedure TFormMain.ShowResult(const Rows: TShipmentRows; const ErrorText: string);
var
  I: Integer;
  Item: TListItem;
begin
  SetBusy(False);
  if ErrorText <> '' then
  begin
    sbStatus.SimpleText := ErrorText;
    Exit;
  end;
  lvShipments.Items.BeginUpdate;
  try
    lvShipments.Items.Clear;
    for I := 0 to High(Rows) do
    begin
      Item := lvShipments.Items.Add;
      Item.Caption := Rows[I].Reference;
      Item.SubItems.Add(Rows[I].Status);
      Item.SubItems.Add(Rows[I].Eta);
    end;
  finally
    lvShipments.Items.EndUpdate;
  end;
  sbStatus.SimpleText := Format('%d shipment(s) loaded', [Length(Rows)]);
end;

procedure TFormMain.FormDestroy(Sender: TObject);
begin
  if FState <> nil then
    FState.Cancel;
end;

end.
