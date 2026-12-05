{$IFDEF FPC}{$MODE DELPHIUNICODE}{$H+}{$ENDIF}
unit Trackberry.Webhooks;

{ Checks that a webhook delivery comes from Trackberry (the Standard Webhooks scheme):
  webhook-signature holds "v1," + the base64 HMAC-SHA256 of "<webhook-id>.<webhook-timestamp>.<body>",
  keyed with the endpoint secret (base64 after "whsec_"). Several signatures may be listed,
  separated by spaces. A delivery whose timestamp is more than 5 minutes from now (either way)
  is refused.

  The API description has no named event models, so the event is a TTrackberryWebhookEvent
  with the envelope fields and the whole event as a TJsonNode; the generated models of the
  objects inside (TShipment, ...) read from Data's members with their FromJson. }

interface

uses
  {$IFDEF FPC}SysUtils{$ELSE}System.SysUtils{$ENDIF},
  Trackberry.Runtime.Json, Trackberry.Runtime.Hash, Trackberry.Runtime.Http,
  Trackberry.Runtime.Types;

const
  { How far webhook-timestamp may be from now, either way, by default (5 minutes). }
  DefaultWebhookToleranceSeconds = 300;

type
  { A webhook delivery that cannot be trusted: do not act on it, answer 400. }
  ETrackberryWebhookError = class(Exception);

  { A verified webhook event (id, type, created_at, api_version, livemode and data members). Owns its
    JSON. A webhook speaks the API version its organization is pinned to, not the SDK's: read
    Data defensively. }
  TTrackberryWebhookEvent = class
  private
    FJson: TJsonNode;
    FId: string;
    FEventType: string;
    FApiVersion: string;
    FCreatedAtText: string;
    FCreatedAt: TDateTime;
    FHasCreatedAt: Boolean;
    FLivemode: Boolean;
    FHasLivemode: Boolean;
    FTest: Boolean;
    FHasTest: Boolean;
  public
    { Takes ownership of AJson. }
    constructor Create(AJson: TJsonNode);
    destructor Destroy; override;
    { The event id (evt_...): deliveries of one event share it, so use it to drop duplicates. }
    property Id: string read FId;
    { The event type, e.g. shipment.erp_ready. }
    property EventType: string read FEventType;
    { The API version the payload is shaped by (the organization's pin). }
    property ApiVersion: string read FApiVersion;
    { When the event happened, as sent (ISO 8601), and parsed (UTC) when HasCreatedAt. }
    property CreatedAtText: string read FCreatedAtText;
    property CreatedAt: TDateTime read FCreatedAt;
    property HasCreatedAt: Boolean read FHasCreatedAt;
    { False for events from a sandbox organization (also marked by the Trackberry-Sandbox: true
      header). Only meaningful when HasLivemode. }
    property Livemode: Boolean read FLivemode;
    property HasLivemode: Boolean read FHasLivemode;
    { True for a test delivery sent from settings (also marked by the Trackberry-Test-Event: true
      header): its data is made up, so acknowledge it and do not act on it. }
    property Test: Boolean read FTest;
    property HasTest: Boolean read FHasTest;
    { The whole event. }
    property Json: TJsonNode read FJson;
    { The event's data member (nil when absent); owned by the event. }
    function Data: TJsonNode;
  end;

  TTrackberryWebhook = class
  public
    { Verifies a delivery from its three headers' values and returns its event (the caller
      frees it). Pass the raw request body exactly as received, before any JSON parsing.
      Raises ETrackberryWebhookError when a header is missing, the timestamp is out of
      tolerance, no signature matches, or the signed body is not JSON; raises EArgumentException
      when the secret is not whsec_ followed by base64. }
    class function Verify(const Payload, WebhookId, WebhookTimestamp, WebhookSignature,
      Secret: string; ToleranceSeconds: Integer = DefaultWebhookToleranceSeconds): TTrackberryWebhookEvent; overload;
    { The same with the raw body as bytes (what a web framework hands you, UTF-8). }
    class function Verify(const Payload: TBytes; const WebhookId, WebhookTimestamp,
      WebhookSignature, Secret: string;
      ToleranceSeconds: Integer = DefaultWebhookToleranceSeconds): TTrackberryWebhookEvent; overload;
    { The same reading webhook-id, webhook-timestamp and webhook-signature from the request
      headers (names are matched case-insensitively). }
    class function Verify(const Payload: string; Headers: THttpHeaders; const Secret: string;
      ToleranceSeconds: Integer = DefaultWebhookToleranceSeconds): TTrackberryWebhookEvent; overload;
    { Verify with the current time given as Unix seconds, for tests. }
    class function VerifyAt(const Payload: TBytes; const WebhookId, WebhookTimestamp,
      WebhookSignature, Secret: string; ToleranceSeconds: Integer;
      NowUnixSeconds: Int64): TTrackberryWebhookEvent;
    { The webhook-signature value Trackberry would send for this delivery. For tests of your
      own endpoint. }
    class function Sign(const Secret, WebhookId: string; Timestamp: Int64;
      const Payload: string): string;
  end;

implementation

const
  SecretPrefix = 'whsec_';
  SignatureVersion = 'v1';
  UnixEpoch = 25569.0;  // 1970-01-01 as a TDateTime
  MaxUnixSeconds = 253402300799;  // 9999-12-31T23:59:59Z

{ ---- event ---- }

function StringMember(Node: TJsonNode; const Name: string): string;
var
  Child: TJsonNode;
begin
  Result := '';
  if (Node <> nil) and (Node.Kind = jkObject) then
  begin
    Child := Node.Find(Name);
    if (Child <> nil) and (Child.Kind = jkString) then
      Result := Child.AsString;
  end;
end;

function BooleanMember(Node: TJsonNode; const Name: string; out Value: Boolean): Boolean;
var
  Child: TJsonNode;
begin
  Value := False;
  Result := False;
  if (Node <> nil) and (Node.Kind = jkObject) then
  begin
    Child := Node.Find(Name);
    if (Child <> nil) and (Child.Kind = jkBoolean) then
    begin
      Value := Child.AsBoolean;
      Result := True;
    end;
  end;
end;

constructor TTrackberryWebhookEvent.Create(AJson: TJsonNode);
begin
  inherited Create;
  FJson := AJson;
  FId := StringMember(FJson, 'id');
  FEventType := StringMember(FJson, 'type');
  FApiVersion := StringMember(FJson, 'api_version');
  FCreatedAtText := StringMember(FJson, 'created_at');
  FHasCreatedAt := (FCreatedAtText <> '') and TryParseIso8601(FCreatedAtText, FCreatedAt);
  FHasLivemode := BooleanMember(FJson, 'livemode', FLivemode);
  FHasTest := BooleanMember(FJson, 'test', FTest);
end;

destructor TTrackberryWebhookEvent.Destroy;
begin
  FJson.Free;
  inherited Destroy;
end;

function TTrackberryWebhookEvent.Data: TJsonNode;
begin
  Result := nil;
  if (FJson <> nil) and (FJson.Kind = jkObject) then
    Result := FJson.Find('data');
end;

{ ---- verification ---- }

function SecretKey(const Secret: string): TBytes;
var
  Encoded: string;
begin
  if Secret = '' then
    raise EArgumentException.Create('The webhook secret is empty.');
  if Copy(Secret, 1, Length(SecretPrefix)) = SecretPrefix then
    Encoded := Copy(Secret, Length(SecretPrefix) + 1, MaxInt)
  else
    Encoded := Secret;
  try
    Result := Base64Decode(Encoded);
  except
    on EConvertError do
      raise EArgumentException.Create('The webhook secret is not whsec_ followed by base64.');
  end;
  if Length(Result) = 0 then
    raise EArgumentException.Create('The webhook secret is empty after whsec_.');
end;

function SignedContent(const Id, Timestamp: string; const Payload: TBytes): TBytes;
var
  Prefix: TBytes;
begin
  Prefix := StringToUtf8Bytes(Id + '.' + Timestamp + '.');
  Result := nil;
  SetLength(Result, Length(Prefix) + Length(Payload));
  if Length(Prefix) > 0 then
    Move(Prefix[0], Result[0], Length(Prefix));
  if Length(Payload) > 0 then
    Move(Payload[0], Result[Length(Prefix)], Length(Payload));
end;

{ Digits only, like Webhooks' own writer: no sign, no spaces. }
function TryParseTimestamp(const S: string; out Seconds: Int64): Boolean;
var
  I: Integer;
begin
  Result := False;
  Seconds := 0;
  if (S = '') or (Length(S) > 18) then
    Exit;
  for I := 1 to Length(S) do
    if (S[I] < '0') or (S[I] > '9') then
      Exit;
  Seconds := TextToInt64(S);
  Result := True;
end;

class function TTrackberryWebhook.VerifyAt(const Payload: TBytes; const WebhookId,
  WebhookTimestamp, WebhookSignature, Secret: string; ToleranceSeconds: Integer;
  NowUnixSeconds: Int64): TTrackberryWebhookEvent;
var
  Seconds, Diff: Int64;
  Expected, Given: TBytes;
  Rest, Candidate, Text: string;
  P, Comma: Integer;
  Matched, Decoded: Boolean;
  Json: TJsonNode;
begin
  if WebhookId = '' then
    raise ETrackberryWebhookError.Create('Missing webhook-id header.');
  if WebhookTimestamp = '' then
    raise ETrackberryWebhookError.Create('Missing webhook-timestamp header.');
  if WebhookSignature = '' then
    raise ETrackberryWebhookError.Create('Missing webhook-signature header.');
  if not TryParseTimestamp(WebhookTimestamp, Seconds) then
    raise ETrackberryWebhookError.Create('webhook-timestamp is not a number of seconds.');
  if Seconds > MaxUnixSeconds then
    raise ETrackberryWebhookError.Create('webhook-timestamp is out of range.');
  Diff := NowUnixSeconds - Seconds;
  if Diff < 0 then
    Diff := -Diff;
  if Diff > ToleranceSeconds then
    raise ETrackberryWebhookError.Create(
      'webhook-timestamp is too far from now: a replay, or a clock out of sync.');

  Expected := HmacSha256(SecretKey(Secret), SignedContent(WebhookId, WebhookTimestamp, Payload));

  Matched := False;
  Rest := WebhookSignature;
  while (Rest <> '') and not Matched do
  begin
    P := Pos(' ', Rest);
    if P = 0 then
    begin
      Candidate := Rest;
      Rest := '';
    end
    else
    begin
      Candidate := Copy(Rest, 1, P - 1);
      Rest := Copy(Rest, P + 1, MaxInt);
    end;
    if Candidate = '' then
      Continue;
    Comma := Pos(',', Candidate);
    if (Comma = 0) or (Copy(Candidate, 1, Comma - 1) <> SignatureVersion) then
      Continue;
    Decoded := True;
    try
      Given := Base64Decode(Copy(Candidate, Comma + 1, MaxInt));
    except
      on EConvertError do
        Decoded := False;
    end;
    if Decoded and ConstantTimeEquals(Given, Expected) then
      Matched := True;
  end;
  if not Matched then
    raise ETrackberryWebhookError.Create(
      'No webhook-signature matches: wrong secret, or the body was changed.');

  Text := Utf8BytesToString(Payload);
  try
    Json := TJsonNode.Parse(Text);
  except
    on E: EJsonError do
      raise ETrackberryWebhookError.Create(ErrorText('The signed body is not JSON: ' +
        ErrorMessage(E)));
  end;
  Result := TTrackberryWebhookEvent.Create(Json);
end;

function CurrentUnixSeconds: Int64;
begin
  Result := Trunc((UtcNow - UnixEpoch) * 86400.0);
end;

class function TTrackberryWebhook.Verify(const Payload: TBytes; const WebhookId,
  WebhookTimestamp, WebhookSignature, Secret: string;
  ToleranceSeconds: Integer): TTrackberryWebhookEvent;
begin
  Result := VerifyAt(Payload, WebhookId, WebhookTimestamp, WebhookSignature, Secret,
    ToleranceSeconds, CurrentUnixSeconds);
end;

class function TTrackberryWebhook.Verify(const Payload, WebhookId, WebhookTimestamp,
  WebhookSignature, Secret: string; ToleranceSeconds: Integer): TTrackberryWebhookEvent;
begin
  Result := VerifyAt(StringToUtf8Bytes(Payload), WebhookId, WebhookTimestamp,
    WebhookSignature, Secret, ToleranceSeconds, CurrentUnixSeconds);
end;

class function TTrackberryWebhook.Verify(const Payload: string; Headers: THttpHeaders;
  const Secret: string; ToleranceSeconds: Integer): TTrackberryWebhookEvent;
begin
  if Headers = nil then
    raise EArgumentException.Create('Headers is nil.');
  Result := VerifyAt(StringToUtf8Bytes(Payload), Headers.Value('webhook-id'),
    Headers.Value('webhook-timestamp'), Headers.Value('webhook-signature'), Secret,
    ToleranceSeconds, CurrentUnixSeconds);
end;

class function TTrackberryWebhook.Sign(const Secret, WebhookId: string; Timestamp: Int64;
  const Payload: string): string;
begin
  Result := SignatureVersion + ',' + Base64Encode(HmacSha256(SecretKey(Secret),
    SignedContent(WebhookId, Int64ToText(Timestamp), StringToUtf8Bytes(Payload))));
end;

end.
