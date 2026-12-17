{$IFDEF FPC}{$MODE DELPHIUNICODE}{$H+}{$ENDIF}
unit ErpWorker.Files;

{ Whole-file helpers for the worker's two JSON files (the state and the demo ERP's records).

  WriteTextFileAtomic never leaves a half-written file behind: it writes Path + '.tmp' and then
  replaces Path with it, so a crash of this process leaves either the old file or the new one. It does not flush to
  the disk first (that is not simple on both compilers), so a power cut can still lose the
  newest write.
  Rename-over-an-existing-file fails on Windows, so there the replace is MoveFileExW with
  MOVEFILE_REPLACE_EXISTING; on Unix a plain rename replaces atomically. }

interface

{ The whole file as text (UTF-8), or '' when there is no such file. }
function ReadTextFile(const Path: string): string;
{ Replaces the file with Text (written as UTF-8) in one step. }
procedure WriteTextFileAtomic(const Path, Text: string);

implementation

uses
  {$IFDEF FPC}SysUtils, Classes{$IFDEF MSWINDOWS}, Windows{$ENDIF}
  {$ELSE}System.SysUtils, System.Classes{$IFDEF MSWINDOWS}, Winapi.Windows{$ENDIF}{$ENDIF},
  Trackberry.Runtime.Json, Trackberry.Runtime.Types;

type
  { What TFileStream takes as a file name: Free Pascal 3.2.2 wants an AnsiString there. }
  TStreamFileName = {$IFDEF FPC}AnsiString{$ELSE}string{$ENDIF};

function ReadTextFile(const Path: string): string;
var
  Stream: TFileStream;
  Bytes: TBytes;
begin
  Result := '';
  if not FileExists(Path) then
    Exit;
  Stream := TFileStream.Create(TStreamFileName(Path), fmOpenRead or fmShareDenyNone);
  try
    Bytes := nil;
    SetLength(Bytes, Stream.Size);
    if Length(Bytes) > 0 then
      Stream.ReadBuffer(Bytes[0], Length(Bytes));
  finally
    Stream.Free;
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
  Stream: TFileStream;
  Bytes: TBytes;
begin
  Temp := Path + '.tmp';
  Bytes := StringToUtf8Bytes(Text);
  Stream := TFileStream.Create(TStreamFileName(Temp), fmCreate);
  try
    if Length(Bytes) > 0 then
      Stream.WriteBuffer(Bytes[0], Length(Bytes));
  finally
    Stream.Free;
  end;
  ReplaceFile(Temp, Path);
end;

end.
