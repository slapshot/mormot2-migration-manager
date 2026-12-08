program MigrationDemo;

{$mode delphi}{$H+}

uses cthreads, BaseUnix, SysUtils, mormot.db.raw.sqlite3.static,
  mormot.ext.migration, mormot.ext.migration.sqlite, mmigration.example.inventory;

var Registry: TSqliteMigrationRegistry;
begin
  fpUmask(&077);
  try
    if ParamCount<>0 then
      raise Exception.Create('Run without arguments in a new private directory');
    PrintSqliteRuntime;
    CreateInventoryV1('demo.sqlite3');
    Registry := NewInventoryRegistry;
    try
      UpgradeInventory('demo.sqlite3',Registry);
    finally Registry.Free; end;
    WriteLn('DEMO_PASS=basic');
  except
    on E: Exception do
    begin
      WriteLn('DEMO_FAIL=',E.ClassName,': ',E.Message);
      ExitCode := 1;
    end;
  end;
end.
