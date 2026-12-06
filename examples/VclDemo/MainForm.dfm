object FormMain: TFormMain
  Left = 0
  Top = 0
  Caption = 'Trackberry shipments'
  ClientHeight = 420
  ClientWidth = 640
  Color = clBtnFace
  Font.Charset = DEFAULT_CHARSET
  Font.Color = clWindowText
  Font.Height = -12
  Font.Name = 'Segoe UI'
  Font.Style = []
  Position = poScreenCenter
  OnDestroy = FormDestroy
  PixelsPerInch = 96
  TextHeight = 15
  object pnlTop: TPanel
    Left = 0
    Top = 0
    Width = 640
    Height = 41
    Align = alTop
    BevelOuter = bvNone
    TabOrder = 0
    DesignSize = (
      640
      41)
    object lblToken: TLabel
      Left = 8
      Top = 14
      Width = 53
      Height = 15
      Caption = 'API token'
    end
    object edToken: TEdit
      Left = 72
      Top = 11
      Width = 400
      Height = 23
      Anchors = [akLeft, akTop, akRight]
      PasswordChar = '*'
      TabOrder = 0
      TextHint = 'tb_... (empty: TRACKBERRY_API_TOKEN)'
    end
    object btnLoad: TButton
      Left = 484
      Top = 10
      Width = 148
      Height = 25
      Anchors = [akTop, akRight]
      Caption = 'Load shipments'
      Default = True
      TabOrder = 1
      OnClick = btnLoadClick
    end
  end
  object lvShipments: TListView
    Left = 0
    Top = 41
    Width = 640
    Height = 360
    Align = alClient
    Columns = <
      item
        Caption = 'Reference'
        Width = 220
      end
      item
        Caption = 'Status'
        Width = 140
      end
      item
        Caption = 'ETA (UTC)'
        Width = 160
      end>
    ReadOnly = True
    RowSelect = True
    TabOrder = 1
    ViewStyle = vsReport
  end
  object sbStatus: TStatusBar
    Left = 0
    Top = 401
    Width = 640
    Height = 19
    Panels = <>
    SimplePanel = True
  end
end
