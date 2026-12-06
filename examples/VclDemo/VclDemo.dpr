program VclDemo;

{ A small VCL window that lists the organization's shipments (reference, status, ETA). Delphi
  only (10 Seattle or later): the call to the API runs on a worker thread so the window stays
  responsive. See MainForm.pas. }

uses
  Vcl.Forms,
  MainForm in 'MainForm.pas' {FormMain};

{$R *.res}

begin
  Application.Initialize;
  Application.MainFormOnTaskbar := True;
  Application.CreateForm(TFormMain, FormMain);
  Application.Run;
end.
