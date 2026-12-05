{$IFDEF FPC}{$MODE DELPHIUNICODE}{$H+}{$ENDIF}
{$Q-}{$R-}
unit Trackberry.Runtime.Hash;

{ SHA-256, HMAC-SHA256, Base64 and random UUIDs in plain Pascal. }

interface

uses
{$IFDEF FPC}
  SysUtils, Classes,
{$ELSE}
  System.SysUtils, System.Classes,
{$ENDIF}
  Trackberry.Runtime.Types;

function Sha256(const Data: TBytes): TBytes;
function HmacSha256(const Key, Data: TBytes): TBytes;
{ Standard alphabet with '=' padding. }
function Base64Encode(const Data: TBytes): string;
{ Strict: the length must be a multiple of 4, only alphabet characters and
  trailing padding are accepted (no whitespace). Raises EConvertError. }
function Base64Decode(const S: string): TBytes;
function ConstantTimeEquals(const A, B: TBytes): Boolean;
{ Lowercase 8-4-4-4-12 UUID version 4 from the operating system CSPRNG. }
function NewUuidV4: string;

implementation

{$IFDEF MSWINDOWS}
const
  BCRYPT_USE_SYSTEM_PREFERRED_RNG = 2;

function BCryptGenRandom(hAlgorithm: Pointer; pbBuffer: Pointer; cbBuffer: Cardinal;
  dwFlags: Cardinal): Longint; stdcall; external 'bcrypt.dll' name 'BCryptGenRandom';
{$ENDIF}

const
  K256: array[0..63] of Cardinal = (
    $428a2f98, $71374491, $b5c0fbcf, $e9b5dba5, $3956c25b, $59f111f1, $923f82a4, $ab1c5ed5,
    $d807aa98, $12835b01, $243185be, $550c7dc3, $72be5d74, $80deb1fe, $9bdc06a7, $c19bf174,
    $e49b69c1, $efbe4786, $0fc19dc6, $240ca1cc, $2de92c6f, $4a7484aa, $5cb0a9dc, $76f988da,
    $983e5152, $a831c66d, $b00327c8, $bf597fc7, $c6e00bf3, $d5a79147, $06ca6351, $14292967,
    $27b70a85, $2e1b2138, $4d2c6dfc, $53380d13, $650a7354, $766a0abb, $81c2c92e, $92722c85,
    $a2bfe8a1, $a81a664b, $c24b8b70, $c76c51a3, $d192e819, $d6990624, $f40e3585, $106aa070,
    $19a4c116, $1e376c08, $2748774c, $34b0bcb5, $391c0cb3, $4ed8aa4a, $5b9cca4f, $682e6ff3,
    $748f82ee, $78a5636f, $84c87814, $8cc70208, $90befffa, $a4506ceb, $bef9a3f7, $c67178f2);

function Ror(X: Cardinal; N: Integer): Cardinal;
begin
  Result := Cardinal((X shr N) or (X shl (32 - N)));
end;

procedure Sha256Block(var H: array of Cardinal; const Block: array of Byte; Offset: Integer);
var
  W: array[0..63] of Cardinal;
  I: Integer;
  A, B, C, D, E, F, G, HH, S0, S1, T1, T2: Cardinal;
begin
  for I := 0 to 15 do
    W[I] := (Cardinal(Block[Offset + I * 4]) shl 24) or (Cardinal(Block[Offset + I * 4 + 1]) shl 16) or
      (Cardinal(Block[Offset + I * 4 + 2]) shl 8) or Cardinal(Block[Offset + I * 4 + 3]);
  for I := 16 to 63 do
  begin
    S0 := Ror(W[I - 15], 7) xor Ror(W[I - 15], 18) xor (W[I - 15] shr 3);
    S1 := Ror(W[I - 2], 17) xor Ror(W[I - 2], 19) xor (W[I - 2] shr 10);
    W[I] := Cardinal(W[I - 16] + S0 + W[I - 7] + S1);
  end;
  A := H[0]; B := H[1]; C := H[2]; D := H[3];
  E := H[4]; F := H[5]; G := H[6]; HH := H[7];
  for I := 0 to 63 do
  begin
    S1 := Ror(E, 6) xor Ror(E, 11) xor Ror(E, 25);
    T1 := Cardinal(HH + S1 + ((E and F) xor ((not E) and G)) + K256[I] + W[I]);
    S0 := Ror(A, 2) xor Ror(A, 13) xor Ror(A, 22);
    T2 := Cardinal(S0 + ((A and B) xor (A and C) xor (B and C)));
    HH := G; G := F; F := E;
    E := Cardinal(D + T1);
    D := C; C := B; B := A;
    A := Cardinal(T1 + T2);
  end;
  H[0] := Cardinal(H[0] + A); H[1] := Cardinal(H[1] + B);
  H[2] := Cardinal(H[2] + C); H[3] := Cardinal(H[3] + D);
  H[4] := Cardinal(H[4] + E); H[5] := Cardinal(H[5] + F);
  H[6] := Cardinal(H[6] + G); H[7] := Cardinal(H[7] + HH);
end;

function Sha256(const Data: TBytes): TBytes;
var
  H: array[0..7] of Cardinal;
  Padded: TBytes;
  Len, PadLen, I: Integer;
  BitLen: Int64;
begin
  H[0] := $6a09e667; H[1] := $bb67ae85; H[2] := $3c6ef372; H[3] := $a54ff53a;
  H[4] := $510e527f; H[5] := $9b05688c; H[6] := $1f83d9ab; H[7] := $5be0cd19;
  Len := Length(Data);
  PadLen := ((Len + 8) div 64 + 1) * 64;
  Padded := nil;
  SetLength(Padded, PadLen);
  if Len > 0 then
    Move(Data[0], Padded[0], Len);
  Padded[Len] := $80;
  BitLen := Int64(Len) * 8;
  for I := 0 to 7 do
    Padded[PadLen - 1 - I] := Byte((BitLen shr (8 * I)) and $FF);
  I := 0;
  while I < PadLen do
  begin
    Sha256Block(H, Padded, I);
    Inc(I, 64);
  end;
  Result := nil;
  SetLength(Result, 32);
  for I := 0 to 7 do
  begin
    Result[I * 4] := Byte(H[I] shr 24);
    Result[I * 4 + 1] := Byte(H[I] shr 16);
    Result[I * 4 + 2] := Byte(H[I] shr 8);
    Result[I * 4 + 3] := Byte(H[I]);
  end;
end;

function HmacSha256(const Key, Data: TBytes): TBytes;
var
  K, Inner, Outer: TBytes;
  I: Integer;
begin
  if Length(Key) > 64 then
    K := Sha256(Key)
  else
    K := Key;
  Inner := nil;
  Outer := nil;
  SetLength(Inner, 64 + Length(Data));
  SetLength(Outer, 64 + 32);
  for I := 0 to 63 do
  begin
    if I < Length(K) then
    begin
      Inner[I] := K[I] xor $36;
      Outer[I] := K[I] xor $5C;
    end
    else
    begin
      Inner[I] := $36;
      Outer[I] := $5C;
    end;
  end;
  if Length(Data) > 0 then
    Move(Data[0], Inner[64], Length(Data));
  K := Sha256(Inner);
  Move(K[0], Outer[64], 32);
  Result := Sha256(Outer);
end;

const
  B64Alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';

function Base64Encode(const Data: TBytes): string;
var
  I, N, Len: Integer;
  V: Cardinal;
begin
  Len := Length(Data);
  Result := '';
  SetLength(Result, ((Len + 2) div 3) * 4);
  N := 0;
  I := 0;
  while I < Len do
  begin
    V := Cardinal(Data[I]) shl 16;
    if I + 1 < Len then V := V or (Cardinal(Data[I + 1]) shl 8);
    if I + 2 < Len then V := V or Cardinal(Data[I + 2]);
    Result[N + 1] := B64Alphabet[1 + ((V shr 18) and $3F)];
    Result[N + 2] := B64Alphabet[1 + ((V shr 12) and $3F)];
    if I + 1 < Len then
      Result[N + 3] := B64Alphabet[1 + ((V shr 6) and $3F)]
    else
      Result[N + 3] := '=';
    if I + 2 < Len then
      Result[N + 4] := B64Alphabet[1 + (V and $3F)]
    else
      Result[N + 4] := '=';
    Inc(N, 4);
    Inc(I, 3);
  end;
end;

function B64Value(C: Char): Integer;
begin
  case C of
    'A'..'Z': Result := Ord(C) - Ord('A');
    'a'..'z': Result := Ord(C) - Ord('a') + 26;
    '0'..'9': Result := Ord(C) - Ord('0') + 52;
    '+': Result := 62;
    '/': Result := 63;
  else
    Result := -1;
  end;
end;

function Base64Decode(const S: string): TBytes;
var
  L, Pad, I, N, Q: Integer;
  V: Cardinal;
  D: Integer;
begin
  L := Length(S);
  if L mod 4 <> 0 then
    raise EConvertError.Create('Invalid Base64: length is not a multiple of 4');
  Pad := 0;
  if L > 0 then
  begin
    if S[L] = '=' then Inc(Pad);
    if (L > 1) and (S[L - 1] = '=') then Inc(Pad);
  end;
  Result := nil;
  SetLength(Result, (L div 4) * 3 - Pad);
  N := 0;
  I := 1;
  while I <= L do
  begin
    V := 0;
    for Q := 0 to 3 do
    begin
      if I + Q > L - Pad then
        D := 0
      else
      begin
        D := B64Value(S[I + Q]);
        if D < 0 then
          raise EConvertError.Create(ErrorText('Invalid Base64 character at position ' + Int64ToText(I + Q)));
      end;
      V := (V shl 6) or Cardinal(D);
    end;
    if N < Length(Result) then begin Result[N] := Byte(V shr 16); Inc(N); end;
    if N < Length(Result) then begin Result[N] := Byte(V shr 8); Inc(N); end;
    if N < Length(Result) then begin Result[N] := Byte(V); Inc(N); end;
    Inc(I, 4);
  end;
end;

function ConstantTimeEquals(const A, B: TBytes): Boolean;
var
  I: Integer;
  Diff: Byte;
begin
  if Length(A) <> Length(B) then
  begin
    Result := False;
    Exit;
  end;
  Diff := 0;
  for I := 0 to Length(A) - 1 do
    Diff := Diff or (A[I] xor B[I]);
  Result := Diff = 0;
end;

procedure FillRandom(var Buf: array of Byte);
{$IFDEF MSWINDOWS}
begin
  if BCryptGenRandom(nil, @Buf[0], Length(Buf), BCRYPT_USE_SYSTEM_PREFERRED_RNG) <> 0 then
    raise Exception.Create('BCryptGenRandom failed');
end;
{$ELSE}
var
  F: TFileStream;
  Got: Integer;
begin
  F := TFileStream.Create('/dev/urandom', fmOpenRead or fmShareDenyNone);
  try
    Got := F.Read(Buf[0], Length(Buf));
  finally
    F.Free;
  end;
  if Got <> Length(Buf) then
    raise Exception.Create('Could not read random bytes from /dev/urandom');
end;
{$ENDIF}

function NewUuidV4: string;
const
  Hex: string = '0123456789abcdef';
var
  B: TBytes;
  I: Integer;
begin
  B := nil;
  SetLength(B, 16);
  FillRandom(B);
  B[6] := (B[6] and $0F) or $40;
  B[8] := (B[8] and $3F) or $80;
  Result := '';
  for I := 0 to 15 do
  begin
    if (I = 4) or (I = 6) or (I = 8) or (I = 10) then
      Result := Result + '-';
    Result := Result + Hex[1 + (B[I] shr 4)] + Hex[1 + (B[I] and $F)];
  end;
end;

end.
