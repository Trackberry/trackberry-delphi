{$IFDEF FPC}{$MODE DELPHIUNICODE}{$H+}{$ENDIF}
unit ErpWorker.Files;

{ Whole-file helpers for the worker's two JSON files (the state and the demo ERP's records).

  WriteTextFileAtomic never leaves a half-written file behind: it writes Path + '.tmp' and then
  replaces Path with it, so a crash of this process leaves either the old file or the new one. It
  does not flush to the disk first (that is not simple on both compilers), so a power cut can
  still lose the newest write. Rename-over-an-existing-file fails on Windows, so there the
  replace is MoveFileExW with MOVEFILE_REPLACE_EXISTING; on Unix a plain rename replaces
  atomically.

  Only a MISSING file means "start fresh". A file that exists but cannot be read or is not what
  was written (empty, truncated, an empty array or object ...) raises EWorkerFileError naming it: starting over
  would let the next write destroy what is in it. }

interface

uses
  {$IFDEF FPC}SysUtils{$ELSE}System.SysUtils{$ENDIF}, Trackberry.Runtime.Json;

type
  { A file of the worker that cannot be used; the message names the file. }
  EWorkerFileError = class(Exception);

{ Whether the file is there (and so must be readable and right). }
function WorkerFileExists(const Path: string): Boolean;
{ The whole file as text (UTF-8). Raises when it cannot be read. }
function ReadTextFile(const Path: string): string;
{ Replaces the file with Text (written as UTF-8) in one step. }
procedure WriteTextFileAtomic(const Path, Text: string);

{ The member Name of an object, which must be there and of that kind; raises EJsonError. }
function RequireMember(Node: TJsonNode; const Name: string; Kind: TJsonKind): TJsonNode;
{ Raises EWorkerFileError for a file whose content is wrong. }
procedure RaiseBadFile(const Path: string; E: Exception);

implementation

uses
  {$IFDEF FPC}Classes{$IFDEF MSWINDOWS}, Windows{$ENDIF}
  {$ELSE}System.Classes{$IFDEF MSWINDOWS}, Winapi.Windows{$ENDIF}{$ENDIF},
  Trackberry.Runtime.Types;

{$IFDEF FPC}{$IFDEF MSWINDOWS}
const
  MOVEFILE_WRITE_THROUGH = $8;  { not in Free Pascal 3.2's Windows unit }
{$ENDIF}{$ENDIF}

function WorkerFileExists(const Path: string): Boolean;
begin
  Result := FileExists(Path);
end;

function ReadTextFile(const Path: string): string;
var
  Handle: THandle;
  Stream: THandleStream;
  Bytes: TBytes;
begin
  Handle := FileOpen(Path, fmOpenRead or fmShareDenyNone);
  if Handle = THandle(-1) then
    raise EInOutError.Create(ErrorText('Cannot open ' + Path));
  try
    Stream := THandleStream.Create(Handle);
    try
      Bytes := nil;
      SetLength(Bytes, Stream.Size);
      if Length(Bytes) > 0 then
        Stream.ReadBuffer(Bytes[0], Length(Bytes));
    finally
      Stream.Free;
    end;
  finally
    FileClose(Handle);
  end;
  Result := Utf8BytesToString(Bytes);
end;

procedure ReplaceFile(const Temp, Path: string);
var
  Done: Boolean;
begin
  {$IFDEF MSWINDOWS}
  Done := MoveFileExW(PWideChar(Temp), PWideChar(Path), MOVEFILE_REPLACE_EXISTING or MOVEFILE_WRITE_THROUGH);
  {$ELSE}
  Done := RenameFile(Temp, Path);
  {$ENDIF}
  if not Done then
    raise EInOutError.Create(ErrorText('Cannot replace ' + Path));
end;

procedure WriteTextFileAtomic(const Path, Text: string);
var
  Temp: string;
  Handle: THandle;
  Stream: THandleStream;
  Bytes: TBytes;
begin
  Temp := Path + '.tmp';
  Bytes := StringToUtf8Bytes(Text);
  Handle := FileCreate(Temp);
  if Handle = THandle(-1) then
    raise EInOutError.Create(ErrorText('Cannot create ' + Temp));
  try
    Stream := THandleStream.Create(Handle);
    try
      if Length(Bytes) > 0 then
        Stream.WriteBuffer(Bytes[0], Length(Bytes));
    finally
      Stream.Free;
    end;
  finally
    FileClose(Handle);
  end;
  ReplaceFile(Temp, Path);
end;

function RequireMember(Node: TJsonNode; const Name: string; Kind: TJsonKind): TJsonNode;
begin
  if (Node = nil) or (Node.Kind <> jkObject) then
    raise EJsonError.Create(ErrorText('an object was expected'));
  Result := Node.Find(Name);
  if Result = nil then
    raise EJsonError.Create(ErrorText('"' + Name + '" is missing'));
  if Result.Kind <> Kind then
    raise EJsonError.Create(ErrorText('"' + Name + '" has the wrong type'));
end;

procedure RaiseBadFile(const Path: string; E: Exception);
begin
  raise EWorkerFileError.Create(ErrorText('Cannot use ' + Path + ': ' + ErrorMessage(E)));
end;

end.
