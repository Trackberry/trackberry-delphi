{$IFDEF FPC}{$MODE DELPHIUNICODE}{$H+}{$ENDIF}
unit TestWebhooks;

{ Standard Webhooks verification: the test vector Trackberry's own signer is tested with. }

interface

procedure RunWebhookTests;

implementation

uses
  {$IFDEF FPC}SysUtils{$ELSE}System.SysUtils{$ENDIF},
  {$IFDEF FPC}DateUtils{$ELSE}System.DateUtils{$ENDIF}, Trackberry.Runtime.Json,
  Trackberry.Runtime.Hash, Trackberry.Runtime.Http, Trackberry.Webhooks, TestHarness,
  Trackberry.Runtime.Types;

const
  Secret = 'whsec_MfKQ9r8GKYqrTwjUPD8ILPZIo2LaLaSw';
  MsgId = 'msg_p5jXN8AQM9LWM0D4loKWxJek';
  Timestamp = 1614265330;
  TimestampText = '1614265330';
  Payload = '{"test": 2432232314}';
  Signature = 'v1,g0hM9SsE+OTPJTGt/tmIKtSyZlE3uFJELVlNIOLJ1OE=';

{ '' when the delivery verifies, else the exception class name. }
function Outcome(NowUnix: Int64; const APayload, AId, ATimestamp, ASignature, ASecret: string): string;
var
  Event: TTrackberryWebhookEvent;
begin
  Result := '';
  try
    Event := TTrackberryWebhook.VerifyAt(StringToUtf8Bytes(APayload), AId, ATimestamp, ASignature,
      ASecret, DefaultWebhookToleranceSeconds, NowUnix);
    Event.Free;
  except
    on E: Exception do
      Result := string(E.ClassName);
  end;
end;

function Verifies(NowUnix: Int64; const APayload, AId, ATimestamp, ASignature, ASecret: string): Boolean;
begin
  Result := Outcome(NowUnix, APayload, AId, ATimestamp, ASignature, ASecret) = '';
end;

function Refused(NowUnix: Int64; const APayload, AId, ATimestamp, ASignature, ASecret: string): Boolean;
begin
  Result := Outcome(NowUnix, APayload, AId, ATimestamp, ASignature, ASecret) = 'ETrackberryWebhookError';
end;

procedure TestSignsLikeTheSigner;
begin
  CheckEqualStr(Signature, TTrackberryWebhook.Sign(Secret, MsgId, Timestamp, Payload), 'the Standard Webhooks vector');
end;

procedure TestAcceptsTheVector;
var
  Event: TTrackberryWebhookEvent;
begin
  Event := TTrackberryWebhook.VerifyAt(StringToUtf8Bytes(Payload), MsgId, TimestampText, Signature,
    Secret, DefaultWebhookToleranceSeconds, Timestamp);
  try
    CheckEqualInt(2432232314, Event.Json.Find('test').AsInt64, 'the body is parsed');
    CheckEqualStr('', Event.EventType, 'no type');
    Check(Event.Data = nil, 'no data');
    Check(not Event.HasLivemode, 'no livemode');
  finally
    Event.Free;
  end;
end;

procedure TestSeveralSignatures;
begin
  Check(Verifies(Timestamp, Payload, MsgId, TimestampText, 'v1,bm90IHRoaXMgb25l v2,whatever ' + Signature, Secret), 'any matching signature among several');
  Check(Verifies(Timestamp, Payload, MsgId, TimestampText, '  ' + Signature + '  ', Secret), 'extra spaces');
end;

procedure TestSecretWithoutPrefix;
begin
  Check(Verifies(Timestamp, Payload, MsgId, TimestampText, Signature, Copy(UnicodeString(Secret), 7, MaxInt)), 'secret without whsec_');
end;

procedure TestTolerance;
begin
  Check(Verifies(Timestamp - 299, Payload, MsgId, TimestampText, Signature, Secret), '-299 s');
  Check(Verifies(Timestamp + 299, Payload, MsgId, TimestampText, Signature, Secret), '+299 s');
  Check(Verifies(Timestamp + 300, Payload, MsgId, TimestampText, Signature, Secret), '300 s is the edge');
  Check(Refused(Timestamp - 301, Payload, MsgId, TimestampText, Signature, Secret), '-301 s');
  Check(Refused(Timestamp + 301, Payload, MsgId, TimestampText, Signature, Secret), '+301 s');
end;

procedure TestCustomTolerance;
var
  Event: TTrackberryWebhookEvent;
begin
  Event := TTrackberryWebhook.VerifyAt(StringToUtf8Bytes(Payload), MsgId, TimestampText, Signature,
    Secret, 3600, Timestamp + 3000);
  try
    Check(Event <> nil, 'a tolerance of an hour accepts 50 minutes');
    CheckEqualInt(2432232314, Event.Json.Find('test').AsInt64, 'and returns the event');
  finally
    Event.Free;
  end;
end;

procedure TestRefusals;
begin
  Check(Refused(Timestamp, '{"test": 2432232315}', MsgId, TimestampText, Signature, Secret), 'changed body');
  Check(Refused(Timestamp, Payload, 'msg_other', TimestampText, Signature, Secret), 'another id');
  Check(Refused(Timestamp, Payload, MsgId, '1614265331', Signature, Secret), 'another timestamp');
  Check(Refused(Timestamp, Payload, MsgId, TimestampText, Signature, 'whsec_' + Base64Encode(StringToUtf8Bytes('012345678901234567890123'))), 'wrong secret');
end;

procedure TestBadSignatures;
begin
  Check(Refused(Timestamp, Payload, MsgId, TimestampText, 'v2,g0hM9SsE+OTPJTGt/tmIKtSyZlE3uFJELVlNIOLJ1OE=', Secret), 'v2 only');
  Check(Refused(Timestamp, Payload, MsgId, TimestampText, 'g0hM9SsE+OTPJTGt/tmIKtSyZlE3uFJELVlNIOLJ1OE=', Secret), 'no version');
  Check(Refused(Timestamp, Payload, MsgId, TimestampText, 'v1,not base64!', Secret), 'not base64');
  Check(Refused(Timestamp, Payload, MsgId, TimestampText, 'v1,', Secret), 'empty signature');
  Check(Refused(Timestamp, Payload, MsgId, TimestampText, 'v1,AAAA', Secret), 'short signature');
  Check(Refused(Timestamp, Payload, MsgId, TimestampText, 'v1', Secret), 'no comma');
  Check(Refused(Timestamp, Payload, MsgId, TimestampText, ',', Secret), 'only a comma');
end;

procedure TestMissingOrMalformedHeaders;
begin
  Check(Refused(Timestamp, Payload, '', TimestampText, Signature, Secret), 'no id');
  Check(Refused(Timestamp, Payload, MsgId, '', Signature, Secret), 'no timestamp');
  Check(Refused(Timestamp, Payload, MsgId, TimestampText, '', Secret), 'no signature');
  Check(Refused(Timestamp, Payload, MsgId, '16142.65330', Signature, Secret), 'decimal timestamp');
  Check(Refused(Timestamp, Payload, MsgId, '-1614265330', Signature, Secret), 'negative timestamp');
  Check(Refused(Timestamp, Payload, MsgId, '+1614265330', Signature, Secret), 'signed timestamp');
  Check(Refused(Timestamp, Payload, MsgId, ' 1614265330', Signature, Secret), 'timestamp with a space');
  Check(Refused(Timestamp, Payload, MsgId, '99999999999999999999', Signature, Secret), 'huge timestamp');
  Check(Refused(Timestamp, Payload, MsgId, '999999999999', Signature, Secret), 'timestamp beyond year 9999');
end;

procedure TestBadSecretIsAnArgumentError;
begin
  CheckEqualStr('EArgumentException', Outcome(Timestamp, Payload, MsgId, TimestampText, Signature, ''), 'empty secret');
  CheckEqualStr('EArgumentException', Outcome(Timestamp, Payload, MsgId, TimestampText, Signature, 'whsec_not base64!'), 'secret not base64');
  CheckEqualStr('EArgumentException', Outcome(Timestamp, Payload, MsgId, TimestampText, Signature, 'whsec_'), 'whsec_ alone');
end;

procedure TestHeaderObjectCaseInsensitiveAndNow;
var
  Headers: THttpHeaders;
  Event: TTrackberryWebhookEvent;
  Now_: Int64;
  Body: string;
begin
  Now_ := Trunc((UtcNow - 25569.0) * 86400.0);
  Body := '{"id":"evt_1"}';
  Headers := THttpHeaders.Create;
  try
    Headers.Add('Webhook-Id', MsgId);
    Headers.Add('WEBHOOK-TIMESTAMP', Int64ToText(Now_));
    Headers.Add('webhook-signature', TTrackberryWebhook.Sign(Secret, MsgId, Now_, Body));
    Event := TTrackberryWebhook.Verify(Body, Headers, Secret);
    try
      CheckEqualStr('evt_1', Event.Id, 'verified from the header object');
    finally
      Event.Free;
    end;
    // the same with the raw bytes
    Event := TTrackberryWebhook.Verify(StringToUtf8Bytes(Body), MsgId, Int64ToText(Now_),
      TTrackberryWebhook.Sign(Secret, MsgId, Now_, Body), Secret);
    Event.Free;
    // and with a string
    Event := TTrackberryWebhook.Verify(Body, MsgId, Int64ToText(Now_),
      TTrackberryWebhook.Sign(Secret, MsgId, Now_, Body), Secret);
    Event.Free;
  finally
    Headers.Free;
  end;
end;

procedure TestOldDeliveryRefusedByDefault;
var
  Headers: THttpHeaders;
  Failed: Boolean;
begin
  Headers := THttpHeaders.Create;
  try
    Headers.Add('webhook-id', MsgId);
    Headers.Add('webhook-timestamp', TimestampText);
    Headers.Add('webhook-signature', Signature);
    Failed := False;
    try
      TTrackberryWebhook.Verify(Payload, Headers, Secret).Free;
    except
      on ETrackberryWebhookError do
        Failed := True;
    end;
    Check(Failed, 'a 2021 delivery is outside the 5 minute tolerance');
  finally
    Headers.Free;
  end;
end;

procedure TestEventFields;
var
  Body, Sig: string;
  Event: TTrackberryWebhookEvent;
begin
  Body := '{"id":"evt_1","type":"shipment.erp_ready","created_at":"2026-12-04T10:00:00Z",' +
    '"api_version":"2026-10-01","livemode":false,"test":true,' +
    '"data":{"object":{"id":"shp_1"},"erp":{"figures_version":"fv_1"}}}';
  Sig := TTrackberryWebhook.Sign(Secret, 'msg_1', Timestamp, Body);
  Event := TTrackberryWebhook.VerifyAt(StringToUtf8Bytes(Body), 'msg_1', TimestampText, Sig, Secret,
    DefaultWebhookToleranceSeconds, Timestamp);
  try
    CheckEqualStr('evt_1', Event.Id, 'id');
    CheckEqualStr('shipment.erp_ready', Event.EventType, 'type');
    CheckEqualStr('2026-10-01', Event.ApiVersion, 'api version');
    CheckEqualStr('2026-12-04T10:00:00Z', Event.CreatedAtText, 'created_at text');
    Check(Event.HasCreatedAt, 'created_at parsed');
    CheckEqualStr('2026-12-04T10:00:00Z', FormatIso8601(Event.CreatedAt), 'created_at value');
    Check(Event.HasLivemode and not Event.Livemode, 'livemode false');
    Check(Event.HasTest and Event.Test, 'test delivery');
    CheckEqualStr('shp_1', Event.Data.Find('object').Find('id').AsString, 'data member');
    CheckEqualStr('fv_1', Event.Data.Find('erp').Find('figures_version').AsString, 'nested data');
    CheckEqualStr('evt_1', Event.Json.Find('id').AsString, 'the whole event');
  finally
    Event.Free;
  end;
end;

procedure TestNonJsonBodyIsRefused;
var
  Sig: string;
begin
  Sig := TTrackberryWebhook.Sign(Secret, MsgId, Timestamp, 'not json');
  CheckEqualStr('ETrackberryWebhookError', Outcome(Timestamp, 'not json', MsgId, TimestampText, Sig, Secret), 'signed but not JSON');
end;

procedure TestUnicodeBodyMatchesBytes;
var
  Body, Sig: string;
  Event: TTrackberryWebhookEvent;
begin
  Body := '{"id":"evt_u","note":"' + #$00E9 + #$4E2D + '"}';
  Sig := TTrackberryWebhook.Sign(Secret, MsgId, Timestamp, Body);
  // the signature is over the UTF-8 bytes
  Event := TTrackberryWebhook.VerifyAt(StringToUtf8Bytes(Body), MsgId, TimestampText, Sig, Secret,
    DefaultWebhookToleranceSeconds, Timestamp);
  try
    CheckEqualStr(#$00E9 + #$4E2D, Event.Json.Find('note').AsString, 'non-ASCII text survives');
  finally
    Event.Free;
  end;
end;

procedure RunWebhookTests;
begin
  RunTest('webhook: signs like Webhooks::Signer', TestSignsLikeTheSigner);
  RunTest('webhook: accepts the test vector', TestAcceptsTheVector);
  RunTest('webhook: several signatures', TestSeveralSignatures);
  RunTest('webhook: secret without its prefix', TestSecretWithoutPrefix);
  RunTest('webhook: timestamp tolerance', TestTolerance);
  RunTest('webhook: custom tolerance', TestCustomTolerance);
  RunTest('webhook: refuses changed deliveries', TestRefusals);
  RunTest('webhook: refuses bad signatures', TestBadSignatures);
  RunTest('webhook: refuses missing or malformed headers', TestMissingOrMalformedHeaders);
  RunTest('webhook: a bad secret is an argument error', TestBadSecretIsAnArgumentError);
  RunTest('webhook: header object, bytes and now', TestHeaderObjectCaseInsensitiveAndNow);
  RunTest('webhook: an old delivery is refused by default', TestOldDeliveryRefusedByDefault);
  RunTest('webhook: event fields', TestEventFields);
  RunTest('webhook: a signed body that is not JSON', TestNonJsonBodyIsRefused);
  RunTest('webhook: non-ASCII body', TestUnicodeBodyMatchesBytes);
end;

end.
