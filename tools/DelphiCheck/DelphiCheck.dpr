program DelphiCheck;

{ Compile check for Delphi: one build of this project compiles every unit of the SDK that Delphi
  can compile (src, src\runtime without the Free Pascal only FpHttp transport, src\generated),
  so a Delphi-only compile error shows up here. It does nothing when run. Open DelphiCheck.dproj
  in Delphi 10 Seattle or later and choose Project > Build (Win32 and Win64), or from a RAD Studio
  command prompt: msbuild DelphiCheck.dproj /t:Build /p:Config=Release /p:Platform=Win32

  Run it before every release: CI only has Free Pascal. Expected: 0 errors, 0 warnings. }

{$APPTYPE CONSOLE}

uses
  Trackberry.Client in '..\..\src\Trackberry.Client.pas',
  Trackberry.Webhooks in '..\..\src\Trackberry.Webhooks.pas',
  Trackberry.ErpSync in '..\..\src\Trackberry.ErpSync.pas',
  Trackberry.Runtime.Client in '..\..\src\runtime\Trackberry.Runtime.Client.pas',
  Trackberry.Runtime.Hash in '..\..\src\runtime\Trackberry.Runtime.Hash.pas',
  Trackberry.Runtime.Http.NetHttp in '..\..\src\runtime\Trackberry.Runtime.Http.NetHttp.pas',
  Trackberry.Runtime.Http.WinHttp in '..\..\src\runtime\Trackberry.Runtime.Http.WinHttp.pas',
  Trackberry.Runtime.Http in '..\..\src\runtime\Trackberry.Runtime.Http.pas',
  Trackberry.Runtime.Json in '..\..\src\runtime\Trackberry.Runtime.Json.pas',
  Trackberry.Runtime.Types in '..\..\src\runtime\Trackberry.Runtime.Types.pas',
  Trackberry.Api.AlertsAndChecks in '..\..\src\generated\Trackberry.Api.AlertsAndChecks.pas',
  Trackberry.Api.Automations in '..\..\src\generated\Trackberry.Api.Automations.pas',
  Trackberry.Api.BiFeeds in '..\..\src\generated\Trackberry.Api.BiFeeds.pas',
  Trackberry.Api.Companies in '..\..\src\generated\Trackberry.Api.Companies.pas',
  Trackberry.Api.CustomerLinks in '..\..\src\generated\Trackberry.Api.CustomerLinks.pas',
  Trackberry.Api.Documents in '..\..\src\generated\Trackberry.Api.Documents.pas',
  Trackberry.Api.Emails in '..\..\src\generated\Trackberry.Api.Emails.pas',
  Trackberry.Api.EmailsAndClaimPacks in '..\..\src\generated\Trackberry.Api.EmailsAndClaimPacks.pas',
  Trackberry.Api.ErpSandbox in '..\..\src\generated\Trackberry.Api.ErpSandbox.pas',
  Trackberry.Api.FreeTime in '..\..\src\generated\Trackberry.Api.FreeTime.pas',
  Trackberry.Api.Labels in '..\..\src\generated\Trackberry.Api.Labels.pas',
  Trackberry.Api.Organization in '..\..\src\generated\Trackberry.Api.Organization.pas',
  Trackberry.Api.PackingLines in '..\..\src\generated\Trackberry.Api.PackingLines.pas',
  Trackberry.Api.PreAllocations in '..\..\src\generated\Trackberry.Api.PreAllocations.pas',
  Trackberry.Api.ProductsAndOrders in '..\..\src\generated\Trackberry.Api.ProductsAndOrders.pas',
  Trackberry.Api.SavedViews in '..\..\src\generated\Trackberry.Api.SavedViews.pas',
  Trackberry.Api.ShipmentActions in '..\..\src\generated\Trackberry.Api.ShipmentActions.pas',
  Trackberry.Api.ShipmentNotes in '..\..\src\generated\Trackberry.Api.ShipmentNotes.pas',
  Trackberry.Api.Shipments in '..\..\src\generated\Trackberry.Api.Shipments.pas',
  Trackberry.Api.Specification in '..\..\src\generated\Trackberry.Api.Specification.pas',
  Trackberry.Api.Warehouse in '..\..\src\generated\Trackberry.Api.Warehouse.pas',
  Trackberry.Api.Webhooks in '..\..\src\generated\Trackberry.Api.Webhooks.pas',
  Trackberry.Models in '..\..\src\generated\Trackberry.Models.pas';

begin
end.
