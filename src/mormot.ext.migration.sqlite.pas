{ SQLite adapter and convenience constructors. The caller owns TSqlDataBase. }
unit mormot.ext.migration.sqlite;

{$mode delphi}{$H+}

interface

uses mormot.core.base, mormot.db.raw.sqlite3,
  mormot.ext.migration.backend, mormot.ext.migration;


type
  TSqliteMigrationBackend = class(TMigrationBackend)
  private
    FDb: TSqlDataBase;
  public
    constructor Create(Db: TSqlDataBase);
    function LedgerIdentity: RawUtf8; override;
    function TransactionActive: Boolean; override;
    procedure BeginWrite; override;
    procedure CommitWrite; override;
    procedure RollbackWrite; override;
    function ApplicationId: Int64; override;
    function CurrentVersion: Int64; override;
    procedure SetVersion(Version: Integer); override;
    function HasHistory: Boolean; override;
    procedure CreateHistory; override;
    procedure ValidateHistorySchema; override;
    function OpenHistory: TMigrationHistoryReader; override;
    procedure ExecuteStatement(const SQL: RawUtf8); override;
    function CheckStatement(const SQL: RawUtf8): Int64; override;
    procedure CheckIntegrity; override;
    procedure RecordSuccess(const Id, Hash, BuildId: RawUtf8;
      FromVersion, ToVersion: Integer; Duration: Int64); override;
  end;

  TSqliteMigrationRegistry = class(TMigrationRegistry)
  public
    constructor Create(const Family: RawUtf8; ApplicationId, BaseVersion: Integer;
      const BaseManifest: RawUtf8); reintroduce;
  end;

  /// Owns its adapter, borrows the connection and registry.
  TSqliteMigrationManager = class(TDatabaseMigrationManager)
  private
    FOwnedBackend: TSqliteMigrationBackend;
  public
    constructor Create(Db: TSqlDataBase; Registry: TMigrationRegistry;
      const BuildId: RawUtf8); reintroduce;
    destructor Destroy; override;
  end;

implementation

uses SysUtils;

const
  SQLITE_HISTORY_DDL: RawUtf8 = 'CREATE TABLE SchemaMigration(' +
    'ToVersion INTEGER PRIMARY KEY,FromVersion INTEGER NOT NULL,' +
    'MigrationId TEXT NOT NULL UNIQUE,DefinitionHash TEXT NOT NULL,' +
    'AppliedAtUtc TEXT NOT NULL,DurationMs INTEGER NOT NULL CHECK(DurationMs>=0),' +
    'BuildId TEXT NOT NULL,CHECK(FromVersion<=ToVersion)) STRICT';


type
  TSqliteMigrationHistoryReader = class(TMigrationHistoryReader)
  private
    FRequest: TSqlRequest;
  public
    constructor Create(Db: TSqlDataBase);
    destructor Destroy; override;
    function Next(out Row: TMigrationLedgerRow): Boolean; override;
  end;

procedure Require(Condition: Boolean; const Msg: string);
begin
  if not Condition then raise Exception.Create(Msg);
end;

constructor TSqliteMigrationHistoryReader.Create(Db: TSqlDataBase);
begin
  inherited Create;
  FRequest.Prepare(Db.DB,'SELECT ToVersion,FromVersion,MigrationId,DefinitionHash,'+
    'AppliedAtUtc,DurationMs,BuildId FROM main.SchemaMigration ORDER BY ToVersion');
end;

destructor TSqliteMigrationHistoryReader.Destroy;
begin
  FRequest.Close;
  inherited Destroy;
end;

function TSqliteMigrationHistoryReader.Next(out Row: TMigrationLedgerRow): Boolean;
var Code: Integer;
begin
  Code := FRequest.Step;
  Result := Code<>SQLITE_DONE;
  if not Result then Exit;
  Require(Code=SQLITE_ROW,'Cannot read migration history');
  Require((FRequest.FieldType(0)=SQLITE_INTEGER) and (FRequest.FieldType(1)=SQLITE_INTEGER) and
    (FRequest.FieldType(2)=SQLITE_TEXT) and (FRequest.FieldType(3)=SQLITE_TEXT) and
    (FRequest.FieldType(4)=SQLITE_TEXT) and (FRequest.FieldType(5)=SQLITE_INTEGER) and
    (FRequest.FieldType(6)=SQLITE_TEXT),'Invalid migration history types');
  Row.ToVersion := FRequest.FieldInt(0);
  Row.FromVersion := FRequest.FieldInt(1);
  Row.Id := RawUtf8(FRequest.FieldBlob(2));
  Row.DefinitionHash := RawUtf8(FRequest.FieldBlob(3));
  Row.AppliedAtUtc := RawUtf8(FRequest.FieldBlob(4));
  Row.DurationMs := FRequest.FieldInt(5);
  Row.BuildId := RawUtf8(FRequest.FieldBlob(6));
end;

constructor TSqliteMigrationBackend.Create(Db: TSqlDataBase);
begin
  inherited Create;
  Require(Db<>nil,'Invalid migration context');
  FDb := Db;
end;

function TSqliteMigrationBackend.LedgerIdentity: RawUtf8;
begin
  Result := SQLITE_HISTORY_DDL;
end;

function TSqliteMigrationBackend.TransactionActive: Boolean;
begin
  Result := FDb.TransactionActive;
end;

procedure TSqliteMigrationBackend.BeginWrite;
begin
  // mORMot TransactionBegin would discard a pre-existing transaction.
  Require(not TransactionActive,'Unexpected migration transaction');
  Require(CheckStatement('PRAGMA foreign_keys')=1,'Migration requires foreign keys');
  Require(CheckStatement('PRAGMA synchronous')=2,'Migration requires synchronous FULL');
  FDb.TransactionBegin(tbImmediate);
end;

procedure TSqliteMigrationBackend.CommitWrite;
begin
  FDb.Commit;
end;

procedure TSqliteMigrationBackend.RollbackWrite;
begin
  FDb.RollBack;
end;

function TSqliteMigrationBackend.ApplicationId: Int64;
begin
  Result := CheckStatement('PRAGMA application_id');
end;

function TSqliteMigrationBackend.CurrentVersion: Int64;
begin
  Result := CheckStatement('PRAGMA user_version');
end;

procedure TSqliteMigrationBackend.SetVersion(Version: Integer);
begin
  FDb.Execute('PRAGMA user_version='+RawUtf8(IntToStr(Version)));
end;

function TSqliteMigrationBackend.HasHistory: Boolean;
begin
  Result := CheckStatement('SELECT count(*) FROM main.sqlite_schema WHERE '+
    'name COLLATE NOCASE=''SchemaMigration''')<>0;
end;

procedure TSqliteMigrationBackend.CreateHistory;
begin
  FDb.Execute(SQLITE_HISTORY_DDL);
end;

procedure TSqliteMigrationBackend.ValidateHistorySchema;
var R: TSqlRequest;
begin
  Require(CheckStatement('SELECT count(*) FROM main.sqlite_schema WHERE '+
    'tbl_name COLLATE NOCASE=''SchemaMigration''')=2,'Invalid migration history objects');
  FillChar(R,SizeOf(R),0);
  try
    R.Prepare(FDb.DB,'SELECT sql FROM main.sqlite_schema WHERE type=''table'' AND name=''SchemaMigration''');
    Require((R.Step=SQLITE_ROW) and (R.FieldBlob(0)=SQLITE_HISTORY_DDL),
      'Invalid migration history schema');
  finally R.Close; end;
end;

function TSqliteMigrationBackend.OpenHistory: TMigrationHistoryReader;
begin
  Result := TSqliteMigrationHistoryReader.Create(FDb);
end;

procedure TSqliteMigrationBackend.ExecuteStatement(const SQL: RawUtf8);
begin
  FDb.Execute(SQL);
end;

function TSqliteMigrationBackend.CheckStatement(const SQL: RawUtf8): Int64;
begin
  FDb.Execute(SQL,Result);
end;

procedure TSqliteMigrationBackend.CheckIntegrity;
var Integrity: RawUtf8;
begin
  FDb.Execute('PRAGMA main.integrity_check',Integrity);
  Require(Integrity='ok','Migration integrity check failed');
  Require(CheckStatement('SELECT count(*) FROM pragma_foreign_key_check')=0,
    'Migration foreign key check failed');
end;

procedure TSqliteMigrationBackend.RecordSuccess(const Id, Hash, BuildId: RawUtf8;
  FromVersion, ToVersion: Integer; Duration: Int64);
const Sql: RawUtf8 = 'INSERT INTO main.SchemaMigration '+
  '(ToVersion,FromVersion,MigrationId,DefinitionHash,AppliedAtUtc,DurationMs,BuildId) '+
  'VALUES(?,?,?,?,strftime(''%Y-%m-%dT%H:%M:%fZ'',''now''),?,?)';
var R: TSqlRequest;
begin
  FillChar(R,SizeOf(R),0);
  try
    R.Prepare(FDb.DB,Sql);
    R.Bind(1,Int64(ToVersion));
    R.Bind(2,Int64(FromVersion));
    R.Bind(3,Id);
    R.Bind(4,Hash);
    R.Bind(5,Duration);
    R.Bind(6,BuildId);
    Require(R.Step=SQLITE_DONE,'Cannot record migration');
  finally R.Close; end;
end;

constructor TSqliteMigrationRegistry.Create(const Family: RawUtf8;
  ApplicationId, BaseVersion: Integer; const BaseManifest: RawUtf8);
begin
  inherited Create(Family,ApplicationId,BaseVersion,BaseManifest,SQLITE_HISTORY_DDL);
end;

constructor TSqliteMigrationManager.Create(Db: TSqlDataBase;
  Registry: TMigrationRegistry; const BuildId: RawUtf8);
begin
  FOwnedBackend := TSqliteMigrationBackend.Create(Db);
  inherited Create(FOwnedBackend,Registry,BuildId);
end;

destructor TSqliteMigrationManager.Destroy;
begin
  FOwnedBackend.Free;
  inherited Destroy;
end;

end.
