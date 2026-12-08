{ Minimal synthetic inventory example. No application-specific dependencies. }
unit mmigration.example.inventory;

{$mode delphi}{$H+}

interface

uses mormot.db.raw.sqlite3, mormot.ext.migration, mormot.ext.migration.sqlite;

function NewInventoryRegistry: TSqliteMigrationRegistry;
procedure CreateInventoryV1(const FileName: string);
procedure UpgradeInventory(const FileName: string; Registry: TSqliteMigrationRegistry);
procedure PrintSqliteRuntime;

implementation

uses SysUtils, mormot.core.base, mormot.ext.migration.types;

procedure Require(Condition: Boolean; const Msg: string);
begin
  if not Condition then raise Exception.Create(Msg);
end;

procedure Configure(Db: TSqlDataBase);
begin
  Db.UseCache := False;
  Db.Execute('PRAGMA foreign_keys=ON');
  Db.Execute('PRAGMA synchronous=FULL');
end;

function NewInventoryRegistry: TSqliteMigrationRegistry;
begin
  Result := TSqliteMigrationRegistry.Create('inventory-demo',1234567,1,
    'inventory-v1:Item(ID,Name)');
  try
    Result.Add('stock-quantity',1,2,[
      'ALTER TABLE Item ADD COLUMN Quantity INTEGER NOT NULL DEFAULT 0',
      'UPDATE Item SET Quantity=10 WHERE ID=1'
    ],['SELECT count(*)=1 FROM Item WHERE ID=1 AND Quantity=10']);
    Result.Add('item-name-index',2,3,[
      'CREATE UNIQUE INDEX IX_Item_Name ON Item(Name)'
    ],['SELECT count(*)=1 FROM sqlite_schema WHERE name=''IX_Item_Name''']);
  except
    Result.Free;
    raise;
  end;
end;

procedure CreateInventoryV1(const FileName: string);
var Db: TSqlDataBase;
begin
  Require(not FileExists(FileName),'Demo refuses to overwrite an existing DB');
  Db := TSqlDataBase.Create(FileName);
  try
    Configure(Db);
    Db.TransactionBegin(tbImmediate);
    try
      Db.Execute('PRAGMA application_id=1234567');
      Db.Execute('PRAGMA user_version=1');
      Db.Execute('CREATE TABLE Item(ID INTEGER PRIMARY KEY,Name TEXT NOT NULL)');
      Db.Execute('INSERT INTO Item VALUES(1,''Demo item'')');
      Db.Commit;
    except
      if Db.TransactionActive then Db.RollBack;
      raise;
    end;
  finally Db.Free; end;
end;

procedure UpgradeInventory(const FileName: string; Registry: TSqliteMigrationRegistry);
var Db: TSqlDataBase; M: TSqliteMigrationManager;
    Report: TDatabaseMigrationReport; S: TMigrationStatus;
    N: Int64; Schema, History: RawUtf8;
begin
  // Only for the newly created synthetic fixture. A real application must
  // validate its entire live schema, data invariants, lease and backup.
  Require(FileExists(FileName),'Expected synthetic v1 database');
  Db := TSqlDataBase.Create(FileName,'',SQLITE_OPEN_READWRITE);
  try
    Configure(Db);
    Db.Execute('SELECT sql FROM sqlite_schema WHERE name=''Item''',Schema);
    Require(Schema='CREATE TABLE Item(ID INTEGER PRIMARY KEY,Name TEXT NOT NULL)',
      'Unexpected demo schema');
    Db.Execute('SELECT count(*) FROM Item WHERE ID=1 AND Name=''Demo item''',N);
    Require(N=1,'Unexpected demo data');
    M := TSqliteMigrationManager.Create(Db,Registry,'inventory-example');
    try
      S := M.Inspect;
      Require((S.CurrentVersion=1) and not S.HasHistory,'Expected unbaselined v1');
      WriteLn('Before: ',M.StatusJson);
      M.Baseline;
      M.Apply;
      Report := M.ReadReport;
      Require((Report.CurrentVersion=3) and (Report.Pending=0) and
        (Length(Report.History)=3),'Unexpected migration report');
      Db.Execute('SELECT Quantity FROM Item WHERE ID=1',N);
      Require(N=10,'Unexpected migrated quantity');
      History := M.HistoryJson;
      M.Apply;
      Require(M.HistoryJson=History,'Replay modified the ledger');
      WriteLn('After: ',M.StatusJson);
      WriteLn('History: ',History);
    finally M.Free; end;
  finally Db.Free; end;
end;

procedure PrintSqliteRuntime;
var Db: TSqlDataBase; V: RawUtf8;
begin
  Db := TSqlDataBase.Create(':memory:');
  try
    Db.Execute('SELECT sqlite_version()',V);
    WriteLn('SQLITE_VERSION=',V);
    Db.Execute('SELECT sqlite_source_id()',V);
    WriteLn('SQLITE_SOURCE_ID=',V);
  finally Db.Free; end;
end;

end.
