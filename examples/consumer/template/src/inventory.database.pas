{ Demonstration application boundary; never use on existing user databases. }
unit inventory.database;

{$mode delphi}{$H+}

interface

uses mormot.core.base, mormot.db.raw.sqlite3,
  mormot.ext.migration, mormot.ext.migration.sqlite;

type
  TInventoryDatabase = class
  private
    FDb: TSqlDataBase;
    FRegistry: TSqliteMigrationRegistry;
    FManager: TSqliteMigrationManager;
    procedure DefineMigrations(TargetVersion: Integer);
    procedure CreateV1(const Journal: RawUtf8);
  public
    constructor Create(Fresh: Boolean; TargetVersion: Integer; const Journal: RawUtf8);
    destructor Destroy; override;
    procedure Upgrade;
    procedure PrintStatus;
    procedure PrintHistory;
  end;

procedure PrintRuntime;

implementation

uses SysUtils, mormot.ext.migration.types;

const
  DB_NAME = 'inventory.sqlite3';
  APP_ID = 1234568;
  FAMILY: RawUtf8 = 'consumer-inventory';
  MANIFEST: RawUtf8 = 'inventory-v1:Item(ID,Name)';

procedure Require(Condition: Boolean; const Msg: string);
begin
  if not Condition then
    raise Exception.Create(Msg);
end;

procedure TInventoryDatabase.DefineMigrations(TargetVersion: Integer);
begin
  FRegistry := TSqliteMigrationRegistry.Create(FAMILY,APP_ID,1,MANIFEST);
  if TargetVersion>=2 then
    FRegistry.Add('stock-quantity',1,2,[
      'ALTER TABLE Item ADD COLUMN Quantity INTEGER NOT NULL DEFAULT 0',
      'UPDATE Item SET Quantity=10 WHERE ID=1'
    ],['SELECT count(*)=1 FROM Item WHERE ID=1 AND Quantity=10']);
  if TargetVersion>=3 then
    FRegistry.Add('unique-name',2,3,[
      'CREATE UNIQUE INDEX IX_Item_Name ON Item(Name)'
    ],['SELECT count(*)=1 FROM sqlite_schema WHERE name=''IX_Item_Name''']);
end;

procedure TInventoryDatabase.CreateV1(const Journal: RawUtf8);
var Value: RawUtf8; N: Int64;
begin
  Require((Journal='delete') or (Journal='wal'),'Invalid journal mode');
  FDb.Execute('PRAGMA journal_mode='+Journal,Value);
  Require(SameText(string(Value),string(Journal)),'Unexpected journal mode');
  FDb.TransactionBegin(tbImmediate);
  try
    FDb.Execute('PRAGMA application_id=1234568');
    FDb.Execute('PRAGMA user_version=1');
    FDb.Execute('CREATE TABLE Item(ID INTEGER PRIMARY KEY,Name TEXT NOT NULL)');
    FDb.Execute('INSERT INTO Item VALUES(1,''Widget''),(2,''Gadget'')');
    FDb.Commit;
  except
    if FDb.TransactionActive then
      FDb.RollBack;
    raise;
  end;
  // Only adopt the fresh schema created by this command.
  FDb.Execute('SELECT sql FROM sqlite_schema WHERE name=''Item''',Value);
  Require(Value='CREATE TABLE Item(ID INTEGER PRIMARY KEY,Name TEXT NOT NULL)',
    'Unexpected inventory schema');
  FDb.Execute('SELECT count(*) FROM Item WHERE (ID=1 AND Name=''Widget'') OR '+
    '(ID=2 AND Name=''Gadget'')',N);
  Require(N=2,'Unexpected inventory fixture');
end;

constructor TInventoryDatabase.Create(Fresh: Boolean; TargetVersion: Integer;
  const Journal: RawUtf8);
var S: TMigrationStatus;
begin
  inherited Create;
  Require((TargetVersion>=2) and (TargetVersion<=3),'Unsupported target');
  if Fresh then
  begin
    Require((Journal='delete') or (Journal='wal'),'Invalid journal mode');
    Require(not FileExists(DB_NAME) and not DirectoryExists(DB_NAME),
      'Refusing to overwrite an existing database');
    FDb := TSqlDataBase.Create(DB_NAME);
  end
  else
  begin
    Require(FileExists(DB_NAME),'Initialize a new demo database first');
    FDb := TSqlDataBase.Create(DB_NAME,'',SQLITE_OPEN_READWRITE);
  end;
  FDb.UseCache := False;
  FDb.Execute('PRAGMA foreign_keys=ON');
  FDb.Execute('PRAGMA synchronous=FULL');
  if Fresh then
    CreateV1(Journal);
  DefineMigrations(TargetVersion);
  FManager := TSqliteMigrationManager.Create(FDb,FRegistry,'inventory-consumer');
  S := FManager.Inspect;
  if Fresh then
  begin
    Require((S.CurrentVersion=1) and not S.HasHistory,'Expected new v1 database');
    FManager.Baseline;
  end
  else
    Require(S.HasHistory,'Explicit baseline required; no adoption of unknown database');
end;

destructor TInventoryDatabase.Destroy;
begin
  FManager.Free;
  FRegistry.Free;
  FDb.Free;
  inherited Destroy;
end;

procedure TInventoryDatabase.Upgrade;
var S: TMigrationStatus;
begin
  FManager.Apply;
  S := FManager.Inspect;
  Require((S.Pending=0) and (S.CurrentVersion=S.TargetVersion),
    'Migration did not reach target');
end;

procedure TInventoryDatabase.PrintStatus;
var Report: TDatabaseMigrationReport;
begin
  Report := FManager.ReadReport;
  WriteLn('CURRENT_VERSION=',Report.CurrentVersion);
  WriteLn('TARGET_VERSION=',Report.TargetVersion);
  WriteLn('PENDING=',Report.Pending);
  WriteLn('STATUS=',FManager.StatusJson);
end;

procedure TInventoryDatabase.PrintHistory;
begin
  WriteLn('HISTORY=',FManager.HistoryJson);
end;

procedure PrintRuntime;
var Db: TSqlDataBase; Value: RawUtf8;
begin
  Db := TSqlDataBase.Create(':memory:');
  try
    Db.Execute('SELECT sqlite_version()',Value);
    WriteLn('SQLITE_VERSION=',Value);
    Db.Execute('SELECT sqlite_source_id()',Value);
    WriteLn('SQLITE_SOURCE_ID=',Value);
  finally
    Db.Free;
  end;
end;

end.
