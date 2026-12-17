{$IFDEF FPC}{$MODE DELPHIUNICODE}{$H+}{$ENDIF}
program ErpPolling;

{ An ERP import loop: every shipment ready for the ERP (or changed since its last export), read
  as an ERP consignment, imported, then recorded as exported with the figures version that was
  imported, so a later change shows up again.

    TRACKBERRY_API_TOKEN=tb_... ErpPolling

  Build it with src, src/runtime and src/generated on the unit search path, for example
    fpc -MDELPHIUNICODE -Fusrc -Fusrc/runtime -Fusrc/generated examples/ErpPolling.dpr }

{$APPTYPE CONSOLE}

uses
  {$IFDEF FPC}SysUtils{$ELSE}System.SysUtils{$ENDIF}, Trackberry.Models,
  Trackberry.Api.ShipmentActions, Trackberry.Api.Shipments, Trackberry.Client,
  Trackberry.Runtime.Types;

procedure ShowRows(Consignment: TErpConsignment);
var
  I: Integer;
  Row: TErpConsignmentLineOrErpConsignmentGroup;
begin
  for I := 0 to Consignment.Lines.Count - 1 do
  begin
    Row := Consignment.Lines[I];
    // Each row is a line or a group, depending on the consignment's grouping.
    if Row is TErpConsignmentLine then
      WriteLn('  line ', TErpConsignmentLine(Row).PackingLineId, ': ',
        TErpConsignmentLine(Row).PalletBoxCount, ' box(es)')
    else if Row is TErpConsignmentGroup then
      WriteLn('  group of ', Length(TErpConsignmentGroup(Row).PackingLineIds), ' line(s)');
  end;
end;

procedure ImportShipment(Client: TTrackberryClient; Shipment: TShipment);
var
  Consignment: TErpConsignment;
  Body: TRecordErpExportRequest;
  Recorded: TErpExport;
begin
  Consignment := Client.Shipments.GetErpConsignment(Shipment.Id);
  try
    WriteLn(Shipment.Id, ' ', Shipment.Reference, ': ', Consignment.Lines.Count,
      ' row(s), figures ', Consignment.FiguresVersion);
    ShowRows(Consignment);

    // ... import the consignment into the ERP here ...

    Body := TRecordErpExportRequest.Create;
    try
      Body.FiguresVersion := Consignment.FiguresVersion;
      // No Idempotency-Key of your own: Trackberry keeps the first answer to a key for 24 hours,
      // errors included, so a key built from the shipment and version would replay an old
      // erp_not_ready or an old success. erp_export is safe to repeat, and the client gives each
      // call a key of its own for its retries.
      try
        Recorded := Client.ShipmentActions.RecordErpExport(Shipment.Id, Body);
        try
          WriteLn('  recorded: ', Recorded.ReviewStatus);
        finally
          Recorded.Free;
        end;
      except
        on E: ETrackberryInvalidRequestError do
          if E.Code = 'unknown_figures_version' then
            // The figures changed while importing: the shipment comes back on the next poll.
            WriteLn('  changed meanwhile (', E.RequestId, '), will import again')
          else
            raise;
      end;
    finally
      Body.Free;
    end;
  finally
    Consignment.Free;
  end;
end;

procedure Run;
var
  Client: TTrackberryClient;
  Pager: TTrackberryPager;
  Params: TListShipmentsParams;
  Page: TListShipmentsResponse;
  Statuses: TArray<string>;
  I: Integer;
  More: Boolean;
begin
  Client := TTrackberryClient.Create('');  // '' reads TRACKBERRY_API_TOKEN
  Pager := TTrackberryPager.Create;
  Params := TListShipmentsParams.Create;
  try
    if Client.IsSandbox then
      WriteLn('Sandbox organization')
    else
      WriteLn('Live organization');

    Statuses := nil;
    SetLength(Statuses, 2);
    Statuses[0] := 'ready';
    Statuses[1] := 'changed_since_export';
    Params.ErpStatus := Statuses;
    Params.UpdatedAfter := FormatIso8601(UtcNow - 7);
    Params.Limit := 100;

    repeat
      if Pager.HasCursor then
        Params.StartingAfter := Pager.Cursor;
      Page := Client.Shipments.ListShipments(Params);
      try
        for I := 0 to Page.Data.Count - 1 do
          ImportShipment(Client, Page.Data[I]);
        More := Pager.Advance(Page);
      finally
        Page.Free;
      end;
    until not More;
  finally
    Params.Free;
    Pager.Free;
    Client.Free;
  end;
end;

begin
  try
    Run;
  except
    on E: ETrackberryError do
    begin
      WriteLn(ErrOutput, E.ErrorMessage, ' (HTTP ', E.StatusCode, ', request ', E.RequestId, ')');
      ExitCode := 1;
    end;
    on E: Exception do
    begin
      WriteLn(ErrOutput, E.ClassName, ': ', E.Message);
      ExitCode := 1;
    end;
  end;
end.
