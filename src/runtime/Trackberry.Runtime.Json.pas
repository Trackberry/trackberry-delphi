{$IFDEF FPC}{$MODE DELPHIUNICODE}{$H+}{$ENDIF}
{$Q-}{$R-}
unit Trackberry.Runtime.Json;

{ Small strict JSON (RFC 8259) document model, parser and writer. }

interface

uses
{$IFDEF FPC}
  SysUtils, Classes, Math, Generics.Collections,
{$ELSE}
  System.SysUtils, System.Classes, System.Math, System.Generics.Collections,
{$ENDIF}
  Trackberry.Runtime.Types;

const
  JsonMaxDepth = 512;

type
  TJsonKind = (jkNull, jkBoolean, jkNumber, jkString, jkArray, jkObject);

  EJsonError = class(Exception);

  TJsonNode = class
  private
    FKind: TJsonKind;
    FBool: Boolean;
    FText: string;           // string value, or the number as written
    FChildren: TObjectList<TJsonNode>;  // array items / object member values
    FNames: array of string; // object member names (parallel to FChildren, may be longer; UnicodeString, not TStringList)
    procedure RequireKind(AKind: TJsonKind; const What: string);
    procedure RequireContainer;
    procedure WriteTo(var Buf: string; var Len: Integer);
  public
    constructor Create(AKind: TJsonKind);
    destructor Destroy; override;
    class function Parse(const Text: string): TJsonNode;
    function ToJson: string;
    property Kind: TJsonKind read FKind;
    function AsString: string;
    function AsBoolean: Boolean;
    function AsInt64: Int64;
    function AsDouble: Double;
    function NumberText: string;
    function IsNull: Boolean;
    function Count: Integer;
    function Items(Index: Integer): TJsonNode;
    function Add(Node: TJsonNode): TJsonNode;
    function Names(Index: Integer): string;
    function Find(const Name: string): TJsonNode;
    function Has(const Name: string): Boolean;
    function Put(const Name: string; Node: TJsonNode): TJsonNode;
    class function NewNull: TJsonNode;
    class function NewBoolean(Value: Boolean): TJsonNode;
    class function NewInt64(Value: Int64): TJsonNode;
    class function NewDouble(Value: Double): TJsonNode;
    class function NewString(const Value: string): TJsonNode;
    class function NewArray: TJsonNode;
    class function NewObject: TJsonNode;
    function Clone: TJsonNode;
  end;

{ Arrays of scalars <-> JSON arrays. The JsonTo... functions give an empty array for
  nil or JSON null and raise EJsonError for anything that is not an array of the
  right item type. The ...ToJson functions return a new array the caller owns. }
function StringArrayToJson(const A: TArray<string>): TJsonNode;
function JsonToStringArray(Node: TJsonNode): TArray<string>;
function Int64ArrayToJson(const A: TArray<Int64>): TJsonNode;
function JsonToInt64Array(Node: TJsonNode): TArray<Int64>;
function DoubleArrayToJson(const A: TArray<Double>): TJsonNode;
function JsonToDoubleArray(Node: TJsonNode): TArray<Double>;
function BooleanArrayToJson(const A: TArray<Boolean>): TJsonNode;
function JsonToBooleanArray(Node: TJsonNode): TArray<Boolean>;

{ True when Name is one of Known (case-sensitive); generated FromJson uses it to
  find the members a schema does not list. }
function IsKnownMember(const Name: string; const Known: array of string): Boolean;

function StringToUtf8Bytes(const S: string): TBytes;
function Utf8BytesToString(const B: TBytes): string;

implementation

{ ---- UTF-8 ---- }

function StringToUtf8Bytes(const S: string): TBytes;
var
  I, N, C, C2, Cp: Integer;
begin
  Result := nil;
  SetLength(Result, Length(S) * 3);
  N := 0;
  I := 1;
  while I <= Length(S) do
  begin
    C := Ord(S[I]);
    Inc(I);
    if (C >= $D800) and (C <= $DBFF) then
    begin
      if I <= Length(S) then
        C2 := Ord(S[I])
      else
        C2 := 0;
      if (C2 >= $DC00) and (C2 <= $DFFF) then
      begin
        Cp := $10000 + ((C - $D800) shl 10) + (C2 - $DC00);
        Inc(I);
      end
      else
        Cp := $FFFD;
    end
    else if (C >= $DC00) and (C <= $DFFF) then
      Cp := $FFFD
    else
      Cp := C;
    if Cp < $80 then
    begin
      Result[N] := Cp; Inc(N);
    end
    else if Cp < $800 then
    begin
      Result[N] := $C0 or (Cp shr 6);
      Result[N + 1] := $80 or (Cp and $3F);
      Inc(N, 2);
    end
    else if Cp < $10000 then
    begin
      Result[N] := $E0 or (Cp shr 12);
      Result[N + 1] := $80 or ((Cp shr 6) and $3F);
      Result[N + 2] := $80 or (Cp and $3F);
      Inc(N, 3);
    end
    else
    begin
      Result[N] := $F0 or (Cp shr 18);
      Result[N + 1] := $80 or ((Cp shr 12) and $3F);
      Result[N + 2] := $80 or ((Cp shr 6) and $3F);
      Result[N + 3] := $80 or (Cp and $3F);
      Inc(N, 4);
    end;
  end;
  SetLength(Result, N);
end;

function Utf8BytesToString(const B: TBytes): string;
var
  I, N, Len, Need, Cp, Min, K: Integer;
  Lead: Integer;
  Ok: Boolean;
begin
  Result := '';
  Len := Length(B);
  SetLength(Result, Len); // UTF-16 units never exceed the byte count
  N := 0;
  I := 0;
  // skip a UTF-8 byte order mark
  if (Len >= 3) and (B[0] = $EF) and (B[1] = $BB) and (B[2] = $BF) then
    I := 3;
  while I < Len do
  begin
    Lead := B[I];
    Inc(I);
    if Lead < $80 then
    begin
      Inc(N); Result[N] := Char(Lead);
      Continue;
    end;
    if (Lead >= $C2) and (Lead <= $DF) then
    begin
      Need := 1; Cp := Lead and $1F; Min := $80;
    end
    else if (Lead >= $E0) and (Lead <= $EF) then
    begin
      Need := 2; Cp := Lead and $0F; Min := $800;
    end
    else if (Lead >= $F0) and (Lead <= $F4) then
    begin
      Need := 3; Cp := Lead and $07; Min := $10000;
    end
    else
    begin
      Inc(N); Result[N] := #$FFFD;
      Continue;
    end;
    Ok := I + Need <= Len;
    if Ok then
      for K := 0 to Need - 1 do
        if (B[I + K] and $C0) <> $80 then
        begin
          Ok := False;
          Break;
        end;
    if Ok then
    begin
      for K := 0 to Need - 1 do
        Cp := (Cp shl 6) or (B[I + K] and $3F);
      if (Cp < Min) or (Cp > $10FFFF) or ((Cp >= $D800) and (Cp <= $DFFF)) then
        Ok := False;
    end;
    if not Ok then
    begin
      Inc(N); Result[N] := #$FFFD;
      Continue;
    end;
    Inc(I, Need);
    if Cp >= $10000 then
    begin
      Dec(Cp, $10000);
      Inc(N); Result[N] := Char($D800 + (Cp shr 10));
      Inc(N); Result[N] := Char($DC00 + (Cp and $3FF));
    end
    else
    begin
      Inc(N); Result[N] := Char(Cp);
    end;
  end;
  SetLength(Result, N);
end;

{ ---- output buffer ---- }

procedure BufAppend(var Buf: string; var Len: Integer; const S: string);
var
  Need: Integer;
begin
  if S = '' then Exit;
  Need := Len + Length(S);
  if Need > Length(Buf) then
  begin
    if Need < 2 * Length(Buf) then
      Need := 2 * Length(Buf);
    if Need < 64 then
      Need := 64;
    SetLength(Buf, Need);
  end;
  Move(S[1], Buf[Len + 1], Length(S) * SizeOf(Char));
  Inc(Len, Length(S));
end;

procedure BufAppendChar(var Buf: string; var Len: Integer; C: Char);
begin
  if Len + 1 > Length(Buf) then
    SetLength(Buf, Length(Buf) * 2 + 64);
  Inc(Len);
  Buf[Len] := C;
end;

procedure BufAppendQuoted(var Buf: string; var Len: Integer; const S: string);
const
  Hex: string = '0123456789abcdef';
var
  I, C: Integer;
begin
  BufAppendChar(Buf, Len, '"');
  for I := 1 to Length(S) do
  begin
    C := Ord(S[I]);
    if C = Ord('"') then
      BufAppend(Buf, Len, '\"')
    else if C = Ord('\') then
      BufAppend(Buf, Len, '\\')
    else if C < $20 then
    begin
      BufAppend(Buf, Len, '\u00');
      BufAppendChar(Buf, Len, Hex[1 + (C shr 4)]);
      BufAppendChar(Buf, Len, Hex[1 + (C and $F)]);
    end
    else
      BufAppendChar(Buf, Len, S[I]);
  end;
  BufAppendChar(Buf, Len, '"');
end;

{ ---- TJsonNode ---- }

constructor TJsonNode.Create(AKind: TJsonKind);
begin
  inherited Create;
  FKind := AKind;
  if AKind in [jkArray, jkObject] then
    FChildren := TObjectList<TJsonNode>.Create(True);
end;

destructor TJsonNode.Destroy;
begin
  FChildren.Free;
  inherited Destroy;
end;

procedure TJsonNode.RequireKind(AKind: TJsonKind; const What: string);
begin
  if FKind <> AKind then
    raise EJsonError.Create(ErrorText('JSON value is not ' + What));
end;

procedure TJsonNode.RequireContainer;
begin
  if not (FKind in [jkArray, jkObject]) then
    raise EJsonError.Create('JSON value is not an array or object');
end;

function TJsonNode.AsString: string;
begin
  RequireKind(jkString, 'a string');
  Result := FText;
end;

function TJsonNode.AsBoolean: Boolean;
begin
  RequireKind(jkBoolean, 'a boolean');
  Result := FBool;
end;

function TJsonNode.AsInt64: Int64;
var
  I: Integer;
begin
  RequireKind(jkNumber, 'a number');
  for I := 1 to Length(FText) do
    if (FText[I] = '.') or (FText[I] = 'e') or (FText[I] = 'E') then
      raise EJsonError.Create(ErrorText('JSON number is not an integer: ' + FText));
  try
    Result := TextToInt64(FText);
  except
    on EConvertError do
      raise EJsonError.Create(ErrorText('JSON number is out of Int64 range: ' + FText));
  end;
end;

function TJsonNode.AsDouble: Double;
begin
  RequireKind(jkNumber, 'a number');
  if not TryStrToDoubleInvariant(FText, Result) then
    raise EJsonError.Create(ErrorText('JSON number cannot be read as a double: ' + FText));
end;

function TJsonNode.NumberText: string;
begin
  RequireKind(jkNumber, 'a number');
  Result := FText;
end;

function TJsonNode.IsNull: Boolean;
begin
  Result := FKind = jkNull;
end;

function TJsonNode.Count: Integer;
begin
  if FChildren = nil then
    Result := 0
  else
    Result := FChildren.Count;
end;

function TJsonNode.Items(Index: Integer): TJsonNode;
begin
  RequireContainer;
  if (Index < 0) or (Index >= FChildren.Count) then
    raise EJsonError.Create(ErrorText('JSON index out of range: ' + Int64ToText(Index)));
  Result := FChildren[Index];
end;

function TJsonNode.Add(Node: TJsonNode): TJsonNode;
begin
  if FKind <> jkArray then
  begin
    Node.Free; // ownership passed to us even when we refuse it
    RequireKind(jkArray, 'an array');
  end;
  if Node = nil then
    Node := NewNull;
  FChildren.Add(Node);
  Result := Node;
end;

function TJsonNode.Names(Index: Integer): string;
begin
  RequireKind(jkObject, 'an object');
  if (Index < 0) or (Index >= FChildren.Count) then
    raise EJsonError.Create(ErrorText('JSON index out of range: ' + Int64ToText(Index)));
  Result := FNames[Index];
end;

function TJsonNode.Find(const Name: string): TJsonNode;
var
  I: Integer;
begin
  Result := nil;
  if FKind <> jkObject then
    Exit;
  for I := 0 to FChildren.Count - 1 do
    if FNames[I] = Name then
    begin
      Result := FChildren[I];
      Exit;
    end;
end;

function TJsonNode.Has(const Name: string): Boolean;
begin
  Result := Find(Name) <> nil;
end;

function TJsonNode.Put(const Name: string; Node: TJsonNode): TJsonNode;
var
  I: Integer;
begin
  if FKind <> jkObject then
  begin
    Node.Free; // ownership passed to us even when we refuse it
    RequireKind(jkObject, 'an object');
  end;
  if Node = nil then
    Node := NewNull;
  for I := 0 to FChildren.Count - 1 do
    if FNames[I] = Name then
    begin
      if FChildren[I] <> Node then
        FChildren[I] := Node; // TObjectList frees the replaced item
      Result := Node;
      Exit;
    end;
  if Length(FNames) = FChildren.Count then
    SetLength(FNames, FChildren.Count * 2 + 4);
  FNames[FChildren.Count] := Name;
  FChildren.Add(Node);
  Result := Node;
end;

class function TJsonNode.NewNull: TJsonNode;
begin
  Result := TJsonNode.Create(jkNull);
end;

class function TJsonNode.NewBoolean(Value: Boolean): TJsonNode;
begin
  Result := TJsonNode.Create(jkBoolean);
  Result.FBool := Value;
end;

class function TJsonNode.NewInt64(Value: Int64): TJsonNode;
begin
  Result := TJsonNode.Create(jkNumber);
  Result.FText := Int64ToText(Value);
end;

class function TJsonNode.NewDouble(Value: Double): TJsonNode;
begin
  if IsNan(Value) or IsInfinite(Value) then
    raise EJsonError.Create('NaN and Infinity cannot be represented in JSON');
  Result := TJsonNode.Create(jkNumber);
  Result.FText := FormatDoubleInvariant(Value);
end;

class function TJsonNode.NewString(const Value: string): TJsonNode;
begin
  Result := TJsonNode.Create(jkString);
  Result.FText := Value;
end;

class function TJsonNode.NewArray: TJsonNode;
begin
  Result := TJsonNode.Create(jkArray);
end;

class function TJsonNode.NewObject: TJsonNode;
begin
  Result := TJsonNode.Create(jkObject);
end;

function TJsonNode.Clone: TJsonNode;
var
  I: Integer;
begin
  Result := TJsonNode.Create(FKind);
  Result.FBool := FBool;
  Result.FText := FText;
  case FKind of
    jkArray:
      for I := 0 to FChildren.Count - 1 do
        Result.FChildren.Add(FChildren[I].Clone);
    jkObject:
      for I := 0 to FChildren.Count - 1 do
      begin
        if Length(Result.FNames) = Result.FChildren.Count then
          SetLength(Result.FNames, Result.FChildren.Count * 2 + 4);
        Result.FNames[Result.FChildren.Count] := FNames[I];
        Result.FChildren.Add(FChildren[I].Clone);
      end;
  end;
end;

procedure TJsonNode.WriteTo(var Buf: string; var Len: Integer);
var
  I: Integer;
begin
  case FKind of
    jkNull: BufAppend(Buf, Len, 'null');
    jkBoolean:
      if FBool then BufAppend(Buf, Len, 'true') else BufAppend(Buf, Len, 'false');
    jkNumber: BufAppend(Buf, Len, FText);
    jkString: BufAppendQuoted(Buf, Len, FText);
    jkArray:
      begin
        BufAppendChar(Buf, Len, '[');
        for I := 0 to FChildren.Count - 1 do
        begin
          if I > 0 then BufAppendChar(Buf, Len, ',');
          FChildren[I].WriteTo(Buf, Len);
        end;
        BufAppendChar(Buf, Len, ']');
      end;
    jkObject:
      begin
        BufAppendChar(Buf, Len, '{');
        for I := 0 to FChildren.Count - 1 do
        begin
          if I > 0 then BufAppendChar(Buf, Len, ',');
          BufAppendQuoted(Buf, Len, FNames[I]);
          BufAppendChar(Buf, Len, ':');
          FChildren[I].WriteTo(Buf, Len);
        end;
        BufAppendChar(Buf, Len, '}');
      end;
  end;
end;

function TJsonNode.ToJson: string;
var
  Buf: string;
  Len: Integer;
begin
  Buf := '';
  Len := 0;
  WriteTo(Buf, Len);
  SetLength(Buf, Len);
  Result := Buf;
end;

{ ---- parser ---- }

type
  TJsonParser = class
  private
    FText: string;
    FPos: Integer;
    FLen: Integer;
    procedure Fail(const Msg: string);
    procedure SkipWhite;
    function ParseValue(Depth: Integer): TJsonNode;
    function ParseObject(Depth: Integer): TJsonNode;
    function ParseArray(Depth: Integer): TJsonNode;
    function ParseString: string;
    function ParseNumber: TJsonNode;
    function ParseHex4: Integer;
    procedure ExpectLiteral(const Lit: string);
  public
    constructor Create(const AText: string);
    function ParseDocument: TJsonNode;
  end;

constructor TJsonParser.Create(const AText: string);
begin
  inherited Create;
  FText := AText;
  FLen := Length(AText);
  FPos := 1;
end;

procedure TJsonParser.Fail(const Msg: string);
var
  I, Line, Col: Integer;
begin
  Line := 1;
  Col := 1;
  for I := 1 to FPos - 1 do
    if FText[I] = #10 then
    begin
      Inc(Line);
      Col := 1;
    end
    else
      Inc(Col);
  raise EJsonError.Create(ErrorText('JSON parse error at position ' + Int64ToText(FPos) +
    ' (line ' + Int64ToText(Line) + ', column ' + Int64ToText(Col) + '): ' + Msg));
end;

procedure TJsonParser.SkipWhite;
begin
  while (FPos <= FLen) and ((FText[FPos] = ' ') or (FText[FPos] = #9) or
    (FText[FPos] = #10) or (FText[FPos] = #13)) do
    Inc(FPos);
end;

procedure TJsonParser.ExpectLiteral(const Lit: string);
var
  I: Integer;
begin
  for I := 1 to Length(Lit) do
  begin
    if (FPos > FLen) or (FText[FPos] <> Lit[I]) then
      Fail('invalid literal, expected ' + Lit);
    Inc(FPos);
  end;
end;

function TJsonParser.ParseHex4: Integer;
var
  I, C, D: Integer;
begin
  Result := 0;
  for I := 1 to 4 do
  begin
    if FPos > FLen then
      Fail('unterminated \u escape');
    C := Ord(FText[FPos]);
    if (C >= Ord('0')) and (C <= Ord('9')) then
      D := C - Ord('0')
    else if (C >= Ord('a')) and (C <= Ord('f')) then
      D := C - Ord('a') + 10
    else if (C >= Ord('A')) and (C <= Ord('F')) then
      D := C - Ord('A') + 10
    else
    begin
      Fail('invalid hex digit in \u escape');
      D := 0;
    end;
    Result := Result * 16 + D;
    Inc(FPos);
  end;
end;

function TJsonParser.ParseString: string;
var
  C: Char;
  Cp, Lo: Integer;
  Buf: string;
  N: Integer;

  procedure Put(Ch: Char);
  begin
    if N >= Length(Buf) then
      SetLength(Buf, Length(Buf) * 2 + 32);
    Inc(N);
    Buf[N] := Ch;
  end;

begin
  // FText[FPos] = '"'
  Inc(FPos);
  Buf := '';
  N := 0;
  while True do
  begin
    if FPos > FLen then
      Fail('unterminated string');
    C := FText[FPos];
    if C = '"' then
    begin
      Inc(FPos);
      Break;
    end;
    if Ord(C) < $20 then
      Fail('unescaped control character in string');
    if C = '\' then
    begin
      Inc(FPos);
      if FPos > FLen then
        Fail('unterminated string');
      C := FText[FPos];
      Inc(FPos);
      case C of
        '"': Put('"');
        '\': Put('\');
        '/': Put('/');
        'b': Put(#8);
        'f': Put(#12);
        'n': Put(#10);
        'r': Put(#13);
        't': Put(#9);
        'u':
          begin
            Cp := ParseHex4;
            if (Cp >= $D800) and (Cp <= $DBFF) then
            begin
              if (FPos + 1 <= FLen) and (FText[FPos] = '\') and (FText[FPos + 1] = 'u') then
              begin
                Inc(FPos, 2);
                Lo := ParseHex4;
                if (Lo < $DC00) or (Lo > $DFFF) then
                  Fail('high surrogate not followed by a low surrogate');
                Put(Char(Cp));
                Put(Char(Lo));
              end
              else
                Fail('lone high surrogate in \u escape');
            end
            else if (Cp >= $DC00) and (Cp <= $DFFF) then
              Fail('lone low surrogate in \u escape')
            else
              Put(Char(Cp));
          end;
      else
        Dec(FPos);
        Fail('invalid escape sequence');
      end;
    end
    else
    begin
      Put(C);
      Inc(FPos);
    end;
  end;
  SetLength(Buf, N);
  Result := Buf;
end;

function TJsonParser.ParseNumber: TJsonNode;
var
  Start: Integer;

  function IsDigit: Boolean;
  begin
    Result := (FPos <= FLen) and (FText[FPos] >= '0') and (FText[FPos] <= '9');
  end;

begin
  Start := FPos;
  if FText[FPos] = '-' then
    Inc(FPos);
  if not IsDigit then
    Fail('invalid number');
  if FText[FPos] = '0' then
  begin
    Inc(FPos);
    if IsDigit then
      Fail('leading zeros are not allowed in numbers');
  end
  else
    while IsDigit do
      Inc(FPos);
  if (FPos <= FLen) and (FText[FPos] = '.') then
  begin
    Inc(FPos);
    if not IsDigit then
      Fail('digit expected after decimal point');
    while IsDigit do
      Inc(FPos);
  end;
  if (FPos <= FLen) and ((FText[FPos] = 'e') or (FText[FPos] = 'E')) then
  begin
    Inc(FPos);
    if (FPos <= FLen) and ((FText[FPos] = '+') or (FText[FPos] = '-')) then
      Inc(FPos);
    if not IsDigit then
      Fail('digit expected in exponent');
    while IsDigit do
      Inc(FPos);
  end;
  Result := TJsonNode.Create(jkNumber);
  Result.FText := Copy(FText, Start, FPos - Start);
end;

function TJsonParser.ParseArray(Depth: Integer): TJsonNode;
begin
  Result := TJsonNode.Create(jkArray);
  try
    Inc(FPos); // [
    SkipWhite;
    if (FPos <= FLen) and (FText[FPos] = ']') then
    begin
      Inc(FPos);
      Exit;
    end;
    while True do
    begin
      Result.Add(ParseValue(Depth + 1));
      SkipWhite;
      if FPos > FLen then
        Fail('unterminated array');
      if FText[FPos] = ',' then
      begin
        Inc(FPos);
        SkipWhite;
        if (FPos <= FLen) and (FText[FPos] = ']') then
          Fail('trailing comma in array');
      end
      else if FText[FPos] = ']' then
      begin
        Inc(FPos);
        Break;
      end
      else
        Fail('expected , or ] in array');
    end;
  except
    Result.Free;
    raise;
  end;
end;

function TJsonParser.ParseObject(Depth: Integer): TJsonNode;
var
  Name: string;
begin
  Result := TJsonNode.Create(jkObject);
  try
    Inc(FPos); // {
    SkipWhite;
    if (FPos <= FLen) and (FText[FPos] = '}') then
    begin
      Inc(FPos);
      Exit;
    end;
    while True do
    begin
      SkipWhite;
      if (FPos > FLen) or (FText[FPos] <> '"') then
        Fail('expected string member name');
      Name := ParseString;
      SkipWhite;
      if (FPos > FLen) or (FText[FPos] <> ':') then
        Fail('expected : after member name');
      Inc(FPos);
      Result.Put(Name, ParseValue(Depth + 1));
      SkipWhite;
      if FPos > FLen then
        Fail('unterminated object');
      if FText[FPos] = ',' then
        Inc(FPos)
      else if FText[FPos] = '}' then
      begin
        Inc(FPos);
        Break;
      end
      else
        Fail('expected , or } in object');
    end;
  except
    Result.Free;
    raise;
  end;
end;

function TJsonParser.ParseValue(Depth: Integer): TJsonNode;
begin
  if Depth > JsonMaxDepth then
    Fail('maximum nesting depth of ' + Int64ToText(JsonMaxDepth) + ' exceeded');
  SkipWhite;
  if FPos > FLen then
    Fail('unexpected end of input');
  case FText[FPos] of
    '{': Result := ParseObject(Depth);
    '[': Result := ParseArray(Depth);
    '"':
      begin
        Result := TJsonNode.Create(jkString);
        try
          Result.FText := ParseString;
        except
          Result.Free;
          raise;
        end;
      end;
    't':
      begin
        ExpectLiteral('true');
        Result := TJsonNode.NewBoolean(True);
      end;
    'f':
      begin
        ExpectLiteral('false');
        Result := TJsonNode.NewBoolean(False);
      end;
    'n':
      begin
        ExpectLiteral('null');
        Result := TJsonNode.NewNull;
      end;
    '-', '0'..'9': Result := ParseNumber;
  else
    Result := nil;
    Fail('unexpected character');
  end;
end;

function TJsonParser.ParseDocument: TJsonNode;
begin
  Result := ParseValue(1);
  try
    SkipWhite;
    if FPos <= FLen then
      Fail('unexpected data after the JSON value');
  except
    Result.Free;
    raise;
  end;
end;

class function TJsonNode.Parse(const Text: string): TJsonNode;
var
  P: TJsonParser;
begin
  P := TJsonParser.Create(Text);
  try
    Result := P.ParseDocument;
  finally
    P.Free;
  end;
end;

function StringArrayToJson(const A: TArray<string>): TJsonNode;
var
  I: Integer;
begin
  Result := TJsonNode.NewArray;
  try
    for I := 0 to Length(A) - 1 do
      Result.Add(TJsonNode.NewString(A[I]));
  except
    Result.Free;
    raise;
  end;
end;

{ The items of an array of one scalar kind, or nil for nil/null. }
function ScalarArrayNode(Node: TJsonNode; Kind: TJsonKind; const Plural, Singular: string): Boolean;
var
  I: Integer;
begin
  Result := (Node <> nil) and (Node.Kind <> jkNull);
  if not Result then
    Exit;
  if Node.Kind <> jkArray then
    raise EJsonError.Create(ErrorText('JSON value is not an array of ' + Plural));
  for I := 0 to Node.Count - 1 do
    if Node.Items(I).Kind <> Kind then
      raise EJsonError.Create(ErrorText('JSON array item ' + Int64ToText(I) + ' is not ' + Singular));
end;

function JsonToStringArray(Node: TJsonNode): TArray<string>;
var
  I: Integer;
begin
  Result := nil;
  if not ScalarArrayNode(Node, jkString, 'strings', 'a string') then
    Exit;
  SetLength(Result, Node.Count);
  for I := 0 to Node.Count - 1 do
    Result[I] := Node.Items(I).AsString;
end;

function Int64ArrayToJson(const A: TArray<Int64>): TJsonNode;
var
  I: Integer;
begin
  Result := TJsonNode.NewArray;
  try
    for I := 0 to Length(A) - 1 do
      Result.Add(TJsonNode.NewInt64(A[I]));
  except
    Result.Free;
    raise;
  end;
end;

function JsonToInt64Array(Node: TJsonNode): TArray<Int64>;
var
  I: Integer;
begin
  Result := nil;
  if not ScalarArrayNode(Node, jkNumber, 'numbers', 'a number') then
    Exit;
  SetLength(Result, Node.Count);
  for I := 0 to Node.Count - 1 do
    Result[I] := Node.Items(I).AsInt64;
end;

function DoubleArrayToJson(const A: TArray<Double>): TJsonNode;
var
  I: Integer;
begin
  Result := TJsonNode.NewArray;
  try
    for I := 0 to Length(A) - 1 do
      Result.Add(TJsonNode.NewDouble(A[I]));
  except
    Result.Free;
    raise;
  end;
end;

function JsonToDoubleArray(Node: TJsonNode): TArray<Double>;
var
  I: Integer;
begin
  Result := nil;
  if not ScalarArrayNode(Node, jkNumber, 'numbers', 'a number') then
    Exit;
  SetLength(Result, Node.Count);
  for I := 0 to Node.Count - 1 do
    Result[I] := Node.Items(I).AsDouble;
end;

function BooleanArrayToJson(const A: TArray<Boolean>): TJsonNode;
var
  I: Integer;
begin
  Result := TJsonNode.NewArray;
  try
    for I := 0 to Length(A) - 1 do
      Result.Add(TJsonNode.NewBoolean(A[I]));
  except
    Result.Free;
    raise;
  end;
end;

function JsonToBooleanArray(Node: TJsonNode): TArray<Boolean>;
var
  I: Integer;
begin
  Result := nil;
  if not ScalarArrayNode(Node, jkBoolean, 'booleans', 'a boolean') then
    Exit;
  SetLength(Result, Node.Count);
  for I := 0 to Node.Count - 1 do
    Result[I] := Node.Items(I).AsBoolean;
end;

function IsKnownMember(const Name: string; const Known: array of string): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := Low(Known) to High(Known) do
    if Known[I] = Name then
    begin
      Result := True;
      Exit;
    end;
end;

end.
