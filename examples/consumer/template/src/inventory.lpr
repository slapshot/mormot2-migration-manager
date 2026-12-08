program InventoryConsumer;

{$mode delphi}{$H+}

uses cthreads, BaseUnix, SysUtils, mormot.core.base,
  mormot.db.raw.sqlite3.static, inventory.database;

var App: TInventoryDatabase; Action: string; Target: Integer; Journal: RawUtf8;
begin
  fpUmask(&077);
  try
    if ParamCount=0 then
      raise Exception.Create('Usage: inventory init delete|wal | upgrade 2|3 | status | history | runtime');
    Action := ParamStr(1);
    Target := 3;
    Journal := '';
    if (Action='runtime') and (ParamCount=1) then
      PrintRuntime
    else
    begin
      if (Action='init') and (ParamCount=2) then
        Journal := RawUtf8(ParamStr(2))
      else if (Action='upgrade') and (ParamCount=2) then
      begin
        if not TryStrToInt(ParamStr(2),Target) then
          raise Exception.Create('Invalid target');
      end
      else if not (((Action='status') or (Action='history')) and (ParamCount=1)) then
        raise Exception.Create('Invalid command');
      App := TInventoryDatabase.Create(Action='init',Target,Journal);
      try
        if Action='upgrade' then
          App.Upgrade;
        if Action='history' then
          App.PrintHistory
        else
          App.PrintStatus;
      finally
        App.Free;
      end;
    end;
    WriteLn('CONSUMER_PASS=',Action);
  except
    on E: Exception do
    begin
      WriteLn('CONSUMER_FAIL=',E.ClassName,': ',E.Message);
      ExitCode := 1;
    end;
  end;
end.
