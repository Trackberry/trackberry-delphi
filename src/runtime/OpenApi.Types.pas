{$IFDEF FPC}{$MODE DELPHIUNICODE}{$H+}{$ENDIF}
{$Q-}{$R-}
unit OpenApi.Types;

{ Shared helpers: scalar array types, ISO 8601 and invariant float formatting. }

interface

uses
  SysUtils;

type
  TInt64Array = array of Int64;
  TDoubleArray = array of Double;
  TBooleanArray = array of Boolean;
  { Arrays of strings in generated code. A dynamic array of UnicodeString, not a
    TStringList: under Free Pascal TStringList stores AnsiString and loses every
    character outside the ANSI code page. }
  TStringArray = array of string;

{ Parses an ISO 8601 / RFC 3339 date or date-time into a TDateTime in UTC.
  Accepts 'YYYY-MM-DD' (midnight UTC), 'YYYY-MM-DDThh:mm[:ss[.fff...]]' followed
  by 'Z' or an offset ('+hh:mm', '+hhmm', '+hh'); no zone means UTC.
  Digits beyond milliseconds are truncated; a leap second (seconds = 60) is clamped
  to :59.999. Raises EConvertError. }
function ParseIso8601(const S: string): TDateTime;
function TryParseIso8601(const S: string; out Value: TDateTime): Boolean;

{ Formats a UTC TDateTime as 'YYYY-MM-DDThh:mm:ssZ', or with '.fff' when the
  value has a non-zero millisecond part. }
function FormatIso8601(Value: TDateTime): string;

{ Invariant float helpers: always '.' as decimal separator, independent of the
  global FormatSettings and of the locale. FormatDoubleInvariant gives the
  shortest form that reads back exactly (positional for 1E-6 <= |x| < 1E21,
  otherwise 'd.dddE+n'); negative zero is '-0'. TryStrToDoubleInvariant accepts
  only JSON number grammar and rejects values beyond the Double range. Both use
  the C runtime's strtod/sprintf (see the implementation). }
function InvariantFormatSettings: TFormatSettings;
function FormatDoubleInvariant(Value: Double): string;
function TryStrToDoubleInvariant(const S: string; out Value: Double): Boolean;
function StrToDoubleInvariant(const S: string): Double;

{ Current UTC time. }
function UtcNow: TDateTime;

implementation

uses
{$IFDEF MSWINDOWS}
  Windows,
{$ENDIF}
{$IFDEF FPC}
  DateUtils,
{$ENDIF}
  Math;

function InvariantFormatSettings: TFormatSettings;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.DecimalSeparator := '.';
  Result.ThousandSeparator := ',';
  Result.DateSeparator := '-';
  Result.TimeSeparator := ':';
  Result.ListSeparator := ',';
end;

{ Float conversion goes through the C runtime on every platform and compiler.
  Neither FPC 3.2.2 nor Delphi converts Double text correctly on Win64 (Extended
  is Double there and StrToFloat/Val/FloatToStrF are not correctly rounded), and
  FloatToStrF caps at 15 digits where Extended is Double. strtod and sprintf are
  correctly rounded on glibc, macOS libc and the Windows C runtime.

  Windows: msvcrt.dll, which ships with every Windows version. sprintf is
  variadic and has no portable way to pass a Double without 'varargs' (and a
  Win64 variadic call needs the value in an integer register too), so the Double
  is passed as its Int64 bit pattern: that is exactly where the variadic callee
  looks for it on Win32 (8 bytes on the stack) and Win64 (R8 / shadow space).
  Other targets: libc, with a real 'varargs' declaration. }
{$IFDEF MSWINDOWS}
function c_strtod(S: PAnsiChar; var EndPtr: PAnsiChar): Double;
  cdecl; external 'msvcrt.dll' name 'strtod';
function c_sprintf(Buf: PAnsiChar; Fmt: PAnsiChar; Bits: Int64): Integer;
  cdecl; external 'msvcrt.dll' name 'sprintf';
{$ELSE}
{$IFDEF FPC}
{$LINKLIB c}
function c_strtod(S: PAnsiChar; var EndPtr: PAnsiChar): Double;
  cdecl; external 'c' name 'strtod';
function c_snprintf(Buf: PAnsiChar; Size: NativeUInt; Fmt: PAnsiChar): Integer;
  cdecl; varargs; external 'c' name 'snprintf';
{$ELSE}
const
{$IFDEF MACOS}
  LibC = '/usr/lib/libSystem.dylib';
{$ELSE}
  LibC = 'libc.so.6';
{$ENDIF}
function c_strtod(S: PAnsiChar; var EndPtr: PAnsiChar): Double;
  cdecl; external LibC name 'strtod';
function c_snprintf(Buf: PAnsiChar; Size: NativeUInt; Fmt: PAnsiChar): Integer;
  cdecl; varargs; external LibC name 'snprintf';
{$ENDIF}
{$ENDIF}

{ strtod on an ASCII string; the whole text must be consumed. FP exceptions are
  masked for the call so an overflow comes back as Infinity, not as a trap. }
function CStrToDouble(const A: AnsiString; out Value: Double): Boolean;
var
  EndPtr, Start: PAnsiChar;
  OldMask: TFPUExceptionMask;
begin
  Start := PAnsiChar(A);
  EndPtr := Start;
  OldMask := SetExceptionMask([exInvalidOp, exDenormalized, exZeroDivide,
    exOverflow, exUnderflow, exPrecision]);
  try
    Value := c_strtod(Start, EndPtr);
  finally
    SetExceptionMask(OldMask);
  end;
  Result := (EndPtr <> Start) and (EndPtr - Start = Length(A));
end;

{ '%.<Digits>e' of Value as ASCII, '.' as decimal point whatever the locale. }
function CFormatExp(Value: Double; Digits: Integer): AnsiString;
var
  Fmt: AnsiString;
  Buf: array[0..127] of AnsiChar;
  N, I: Integer;
  OldMask: TFPUExceptionMask;
begin
  Fmt := AnsiString('%.' + IntToStr(Digits) + 'e');
  FillChar(Buf, SizeOf(Buf), 0);
  OldMask := SetExceptionMask([exInvalidOp, exDenormalized, exZeroDivide,
    exOverflow, exUnderflow, exPrecision]);
  try
{$IFDEF MSWINDOWS}
    N := c_sprintf(@Buf[0], PAnsiChar(Fmt), PInt64(@Value)^);
{$ELSE}
    N := c_snprintf(@Buf[0], SizeOf(Buf), PAnsiChar(Fmt), Value);
{$ENDIF}
  finally
    SetExceptionMask(OldMask);
  end;
  if N < 0 then
    N := 0;
  if N > SizeOf(Buf) - 1 then
    N := SizeOf(Buf) - 1;
  SetString(Result, PAnsiChar(@Buf[0]), N);
  for I := 1 to Length(Result) do
    if Result[I] = ',' then
      Result[I] := '.';
end;

function FormatDoubleInvariant(Value: Double): string;
var
  Raw: AnsiString;
  Back: Double;
  Neg: Boolean;
  Digits: string;
  Exp10, P, I, K: Integer;

  function Build(const Dg: string; Ex: Integer): string;
  var
    Z: Integer;
  begin
    if (Ex >= 21) or (Ex < -6) then
    begin
      Result := Dg[1];
      if Length(Dg) > 1 then
        Result := Result + '.' + Copy(Dg, 2, MaxInt);
      if Ex < 0 then
        Result := Result + 'E-' + IntToStr(-Ex)
      else
        Result := Result + 'E+' + IntToStr(Ex);
    end
    else if Ex >= 0 then
    begin
      if Length(Dg) <= Ex + 1 then
      begin
        Result := Dg;
        for Z := 1 to Ex + 1 - Length(Dg) do
          Result := Result + '0';
      end
      else
        Result := Copy(Dg, 1, Ex + 1) + '.' + Copy(Dg, Ex + 2, MaxInt);
    end
    else
    begin
      Result := '0.';
      for Z := 1 to -Ex - 1 do
        Result := Result + '0';
      Result := Result + Dg;
    end;
  end;

begin
  if IsNaN(Value) then
  begin
    Result := 'NaN';
    Exit;
  end;
  if IsInfinite(Value) then
  begin
    if Value < 0 then Result := '-Infinity' else Result := 'Infinity';
    Exit;
  end;
  { The sign bit decides, so negative zero is written as '-0' (and reads back
    as negative zero). }
  Neg := PInt64(@Value)^ < 0;
  if Value = 0 then
  begin
    if Neg then Result := '-0' else Result := '0';
    Exit;
  end;
  { Shortest of 1..17 significant digits that strtod reads back exactly. }
  Raw := '';
  for P := 1 to 17 do
  begin
    Raw := CFormatExp(Abs(Value), P - 1);
    if CStrToDouble(Raw, Back) and (Back = Abs(Value)) then
      Break;
  end;
  { Raw is 'd[.ddd]e[+-]XX'. }
  K := Pos('e', string(Raw));
  Digits := '';
  for I := 1 to K - 1 do
    if Raw[I] <> '.' then
      Digits := Digits + Char(Raw[I]);
  Exp10 := StrToInt(string(Copy(Raw, K + 1, MaxInt)));
  while (Length(Digits) > 1) and (Digits[Length(Digits)] = '0') do
    Delete(Digits, Length(Digits), 1);
  Result := Build(Digits, Exp10);
  if Neg then
    Result := '-' + Result;
end;

{ JSON number grammar: -? (0 | [1-9][0-9]*) (. [0-9]+)? ([eE] [+-]? [0-9]+)?
  Anything else (hex, inf, nan, a leading '+', spaces, a locale comma) is
  rejected before strtod sees it. A value beyond the Double range is rejected
  too; an underflow reads as 0 or a denormal. }
function IsJsonNumberText(const S: string): Boolean;
var
  I, L: Integer;

  function Digits: Boolean;
  begin
    Result := False;
    while (I <= L) and (S[I] >= '0') and (S[I] <= '9') do
    begin
      Result := True;
      Inc(I);
    end;
  end;

begin
  Result := False;
  L := Length(S);
  I := 1;
  if (I <= L) and (S[I] = '-') then
    Inc(I);
  if I > L then Exit;
  if S[I] = '0' then
    Inc(I)
  else if not Digits then
    Exit;
  if (I <= L) and (S[I] = '.') then
  begin
    Inc(I);
    if not Digits then Exit;
  end;
  if (I <= L) and ((S[I] = 'e') or (S[I] = 'E')) then
  begin
    Inc(I);
    if (I <= L) and ((S[I] = '+') or (S[I] = '-')) then
      Inc(I);
    if not Digits then Exit;
  end;
  Result := I > L;
end;

function TryStrToDoubleInvariant(const S: string; out Value: Double): Boolean;
var
  A: AnsiString;
  I: Integer;
begin
  Value := 0;
  Result := False;
  if not IsJsonNumberText(S) then
    Exit;
  SetLength(A, Length(S));
  for I := 1 to Length(S) do
    A[I] := AnsiChar(Ord(S[I]));
  if not CStrToDouble(A, Value) then
    Exit;
  Result := not IsInfinite(Value);
end;

function StrToDoubleInvariant(const S: string): Double;
begin
  if not TryStrToDoubleInvariant(S, Result) then
    raise EConvertError.Create('Invalid number: ' + S);
end;

function UtcNow: TDateTime;
{$IFDEF MSWINDOWS}
var
  ST: Windows.TSystemTime; // not SysUtils.TSystemTime (FPC has its own)
begin
  Windows.GetSystemTime(ST);
  Result := EncodeDate(ST.wYear, ST.wMonth, ST.wDay) +
    EncodeTime(ST.wHour, ST.wMinute, ST.wSecond, ST.wMilliseconds);
end;
{$ELSE}
{$IFDEF FPC}
begin
  Result := LocalTimeToUniversal(Now);
end;
{$ELSE}
begin
  Result := Now;
end;
{$ENDIF}
{$ENDIF}

function TryParseIso8601(const S: string; out Value: TDateTime): Boolean;
var
  P, L: Integer;

  function ReadDigits(Count: Integer; out N: Integer): Boolean;
  var
    I: Integer;
  begin
    Result := False;
    N := 0;
    if P + Count - 1 > L then
      Exit;
    for I := 0 to Count - 1 do
    begin
      if (S[P + I] < '0') or (S[P + I] > '9') then
        Exit;
      N := N * 10 + (Ord(S[P + I]) - Ord('0'));
    end;
    Inc(P, Count);
    Result := True;
  end;

var
  Y, Mo, D, H, Mi, Sec, Ms, OffH, OffM, N, Digits: Integer;
  DatePart, TimePart: TDateTime;
  Sign: Integer;
  Frac: Integer;
begin
  Result := False;
  Value := 0;
  L := Length(S);
  P := 1;
  H := 0; Mi := 0; Sec := 0; Ms := 0; OffH := 0; OffM := 0; Sign := 1;

  if not ReadDigits(4, Y) then Exit;
  if (P > L) or (S[P] <> '-') then Exit;
  Inc(P);
  if not ReadDigits(2, Mo) then Exit;
  if (P > L) or (S[P] <> '-') then Exit;
  Inc(P);
  if not ReadDigits(2, D) then Exit;
  if not TryEncodeDate(Y, Mo, D, DatePart) then Exit;

  if P > L then
  begin
    Value := DatePart;
    Result := True;
    Exit;
  end;

  if not ((S[P] = 'T') or (S[P] = 't') or (S[P] = ' ')) then Exit;
  Inc(P);
  if not ReadDigits(2, H) then Exit;
  if (P > L) or (S[P] <> ':') then Exit;
  Inc(P);
  if not ReadDigits(2, Mi) then Exit;
  if (P <= L) and (S[P] = ':') then
  begin
    Inc(P);
    if not ReadDigits(2, Sec) then Exit;
    if (P <= L) and ((S[P] = '.') or (S[P] = ',')) then
    begin
      Inc(P);
      Digits := 0;
      Frac := 0;
      while (P <= L) and (S[P] >= '0') and (S[P] <= '9') do
      begin
        if Digits < 3 then
          Frac := Frac * 10 + (Ord(S[P]) - Ord('0'));
        Inc(Digits);
        Inc(P);
      end;
      if Digits = 0 then Exit;
      while Digits < 3 do
      begin
        Frac := Frac * 10;
        Inc(Digits);
      end;
      Ms := Frac;
    end;
  end;
  if Sec = 60 then
  begin
    // leap second (RFC 3339): TDateTime cannot hold it, clamp to the last millisecond
    // of the minute
    Sec := 59;
    Ms := 999;
  end;
  if not TryEncodeTime(H, Mi, Sec, Ms, TimePart) then Exit;

  if P <= L then
  begin
    if (S[P] = 'Z') or (S[P] = 'z') then
      Inc(P)
    else if (S[P] = '+') or (S[P] = '-') then
    begin
      if S[P] = '-' then Sign := -1;
      Inc(P);
      if not ReadDigits(2, OffH) then Exit;
      if (P <= L) and (S[P] = ':') then
      begin
        Inc(P);
        if not ReadDigits(2, OffM) then Exit; // '+01:' is not an offset
      end
      else if P <= L then
        if not ReadDigits(2, OffM) then Exit;
      if (OffH > 23) or (OffM > 59) then Exit;
    end
    else
      Exit;
  end;
  if P <= L then Exit;

  N := Sign * (OffH * 60 + OffM);
  Value := DatePart + TimePart - N / 1440.0;
  Result := True;
end;

function ParseIso8601(const S: string): TDateTime;
begin
  if not TryParseIso8601(S, Result) then
    raise EConvertError.Create('Invalid ISO 8601 date/time: ' + S);
end;

function FormatIso8601(Value: TDateTime): string;
var
  Y, Mo, D, H, Mi, Sec, Ms: Word;
begin
  DecodeDate(Value, Y, Mo, D);
  DecodeTime(Value, H, Mi, Sec, Ms);
  Result := Format('%.4d-%.2d-%.2dT%.2d:%.2d:%.2d', [Y, Mo, D, H, Mi, Sec]);
  if Ms <> 0 then
    Result := Result + Format('.%.3d', [Ms]);
  Result := Result + 'Z';
end;

end.
