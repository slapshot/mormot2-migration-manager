program MigrationMulti;

{$mode delphi}{$H+}

uses cthreads, BaseUnix, SysUtils, mormot.db.raw.sqlite3.static,
  mormot.ext.migration, mormot.ext.migration.sqlite, mmigration.example.inventory;

var Registry: TSqliteMigrationRegistry;
begin
  fpUmask(&077);
  try
    if ParamCount<>0 then
      raise Exception.Create('Run without arguments in a new private directory');
    if FileExists('customer-a.sqlite3') or FileExists('customer-b.sqlite3') then
      raise Exception.Create('Demo refuses existing databases');
    PrintSqliteRuntime;
    CreateInventoryV1('customer-a.sqlite3');
    CreateInventoryV1('customer-b.sqlite3');
    Registry := NewInventoryRegistry;
    try
      // Sequential reuse of one sealed registry; independent connections.
      // The separate stress suite tests true multiprocess concurrency.
      UpgradeInventory('customer-a.sqlite3',Registry);
      UpgradeInventory('customer-b.sqlite3',Registry);
    finally Registry.Free; end;
    WriteLn('DEMO_PASS=multiple-databases');
  except
    on E: Exception do
    begin
      WriteLn('DEMO_FAIL=',E.ClassName,': ',E.Message);
      ExitCode := 1;
    end;
  end;
end.
