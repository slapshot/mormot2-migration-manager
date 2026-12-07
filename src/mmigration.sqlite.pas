{ Versioned SQLite migration engine, independent of application domain.
  Borrowed connection, exclusive use: caller owns lease, backups and schema validation.
  Reviewed SQL definitions, never untrusted user input. }
unit mmigration.sqlite;

{$mode delphi}{$H+}

interface

uses mormot.core.base, mormot.db.raw.sqlite3, mmigration.types;

type
  /// Immutable definition, owned by the registry.
  TDatabaseMigration = class
  private
    FId, FHash: RawUtf8;
    FFrom, FTo: Integer;
    FSql, FChecks: array of RawUtf8;
    constructor Create(const Family, Id: RawUtf8; FromVersion, ToVersion: Integer;
      const Statements, Checks: array of RawUtf8);
    procedure Execute(Db: TSqlDataBase);
  public
    property Id: RawUtf8 read FId;
    property DefinitionHash: RawUtf8 read FHash;
    property FromVersion: Integer read FFrom;
    property ToVersion: Integer read FTo;
  end;

  /// Linear chain for one family. Immutable after Seal.
  TMigrationRegistry = class
  private
    FFamily, FBaseHash: RawUtf8;
    FApplicationId, FBaseVersion: Integer;
    FSteps: array of TDatabaseMigration;
    FSealed: Boolean;
    function GetTargetVersion: Integer;
    function StepTo(Version: Integer): TDatabaseMigration;
    function BaselineId(Version: Integer): RawUtf8;
    function BaselineHash(Version: Integer): RawUtf8;
  public
    /// BaseManifest is a stable definition, not a live schema fingerprint.
    constructor Create(const Family: RawUtf8; ApplicationId, BaseVersion: Integer;
      const BaseManifest: RawUtf8);
    destructor Destroy; override;
    /// Copies arrays; each check returns integer 1.
    procedure Add(const Id: RawUtf8; FromVersion, ToVersion: Integer;
      const Statements, Checks: array of RawUtf8);
    procedure Seal;
    property TargetVersion: Integer read GetTargetVersion;
  end;

  TMigrationStatus = record
    CurrentVersion, TargetVersion, Pending: Integer;
    HasHistory: Boolean;
  end;

  /// Coordinates transactions and ledger. Borrowed DB and registry must
  /// outlive the manager; no concurrent sharing of the connection.
  TDatabaseMigrationManager = class
  private
    FDb: TSqlDataBase;
    FRegistry: TMigrationRegistry;
    FBuild: RawUtf8;
    procedure BeginWrite;
    procedure FinishWrite;
    procedure CheckIntegrity;
    procedure ValidateHistory(Current: Integer);
    procedure RecordSuccess(const Id, Hash: RawUtf8; FromVersion, ToVersion: Integer;
      Duration: Int64);
  public
    constructor Create(Db: TSqlDataBase; Registry: TMigrationRegistry; const BuildId: RawUtf8);
    /// Non-mutating inspection of identity, version and existing ledger.
    function Inspect: TMigrationStatus;
    /// Status and plan in JSON, without application data or paths.
    function StatusJson: RawUtf8;
    /// Exports verified ledger; no application data.
    function HistoryJson: RawUtf8;
    /// View-independent DTO, on an already serialized connection.
    function ReadReport: TDatabaseMigrationReport;
    /// Explicit adoption of caller-validated schema, without fabricated history.
    procedure Baseline;
    /// One transaction per step; no implicit baseline.
    /// After an uncertain outcome, reopen and inspect before retry.
    procedure Apply;
  end;

{$ifdef MM_NATIVE_TESTS}
type
  TMigrationTestPoint = (mtpBeforeStatements, mtpAfterStatement,
    mtpAfterValidation, mtpAfterLedger, mtpAfterVersion, mtpBeforeCommit,
    mtpAfterCommit, mtpBeforeBegin, mtpAfterBegin, mtpAfterInspect,
    mtpAfterChecks, mtpAfterIdleCommit);
  // Synchronous thread-local test probe; no SQL or mutation in callback.
  TMigrationTestProbe = procedure(Point: TMigrationTestPoint;
    StatementNumber: Integer; InTransaction: Boolean);

procedure SetMigrationTestProbe(Probe: TMigrationTestProbe);

/// Injects a rollback after migration SQL and before updating the ledger.
procedure SetMigrationCommitTestFailure(Enabled: Boolean);
{$endif}

implementation

uses SysUtils, mormot.crypt.core;

const
  HISTORY_DDL: RawUtf8 = 'CREATE TABLE SchemaMigration(' +
    'ToVersion INTEGER PRIMARY KEY,FromVersion INTEGER NOT NULL,' +
    'MigrationId TEXT NOT NULL UNIQUE,DefinitionHash TEXT NOT NULL,' +
    'AppliedAtUtc TEXT NOT NULL,DurationMs INTEGER NOT NULL CHECK(DurationMs>=0),' +
    'BuildId TEXT NOT NULL,CHECK(FromVersion<=ToVersion)) STRICT';

{$ifdef MM_NATIVE_TESTS}
threadvar
  FailMigrationCommit: Boolean;
  MigrationTestProbe: TMigrationTestProbe;

procedure SetMigrationTestProbe(Probe: TMigrationTestProbe);
begin
  MigrationTestProbe := Probe;
end;

procedure NotifyMigrationTestPoint(Point: TMigrationTestPoint;
  StatementNumber: Integer; Db: TSqlDataBase);
begin
  if Assigned(MigrationTestProbe) then
    MigrationTestProbe(Point,StatementNumber,Db.TransactionActive);
end;

procedure SetMigrationCommitTestFailure(Enabled: Boolean);
begin
  FailMigrationCommit := Enabled;
end;
{$endif}

procedure Require(Condition: Boolean; const Msg: string);
begin
  if not Condition then raise Exception.Create(Msg);
end;

function Num(N: Int64): RawUtf8;
begin
  Result := RawUtf8(IntToStr(N));
end;

function Scalar(Db: TSqlDataBase; const SQL: RawUtf8): Int64;
begin
  Db.Execute(SQL,Result);
end;

/// ASCII tokens safe for JSON output.
function ValidToken(const S: RawUtf8): Boolean;
var I: Integer;
begin
  Result := False;
  if (Length(S)=0) or (Length(S)>120) then Exit;
  for I := 1 to Length(S) do
    if not (S[I] in ['a'..'z','A'..'Z','0'..'9','-','_','.']) then Exit;
  Result := True;
end;

/// Canonical UTC ISO format produced by SQLite, safe to export in JSON.
function ValidTimestamp(const S: RawUtf8): Boolean;
var I: Integer;
begin
  Result := False;
  if Length(S)<>24 then Exit;
  for I := 1 to 24 do
    case I of
      5,8: if S[I]<>'-' then Exit;
      11: if S[I]<>'T' then Exit;
      14,17: if S[I]<>':' then Exit;
      20: if S[I]<>'.' then Exit;
      24: if S[I]<>'Z' then Exit;
    else
      if not (S[I] in ['0'..'9']) then Exit;
    end;
  Result := True;
end;

/// Byte framing avoids ambiguous manifest concatenation.
function Frame(const S: RawUtf8): RawUtf8;
begin
  Result := Num(Length(S))+':'+S;
end;

constructor TDatabaseMigration.Create(const Family, Id: RawUtf8;
  FromVersion, ToVersion: Integer; const Statements, Checks: array of RawUtf8);
var I: Integer; Payload: RawUtf8;
begin
  inherited Create;
  Require(ValidToken(Id) and (Copy(Id,1,9)<>'baseline-'),'Invalid migration id');
  Require((Length(Statements)>0) and (Length(Checks)>0),'Migration requires SQL and checks');
  FId := Id;
  FFrom := FromVersion;
  FTo := ToVersion;
  Payload := Frame('sql-v1')+Frame(Family)+Frame(Id)+Frame(Num(FFrom))+Frame(Num(FTo));
  SetLength(FSql,Length(Statements));
  Payload := Payload+Frame(Num(Length(Statements)));
  for I := Low(Statements) to High(Statements) do
  begin
    Require((Statements[I]<>'') and (Pos(#0,Statements[I])=0),'Invalid migration SQL');
    FSql[I] := Statements[I];
    Payload := Payload+Frame(Statements[I]);
  end;
  SetLength(FChecks,Length(Checks));
  Payload := Payload+Frame(Num(Length(Checks)));
  for I := Low(Checks) to High(Checks) do
  begin
    Require((Checks[I]<>'') and (Pos(#0,Checks[I])=0),'Invalid migration check');
    FChecks[I] := Checks[I];
    Payload := Payload+Frame(Checks[I]);
  end;
  FHash := Sha256(Payload);
end;

procedure TDatabaseMigration.Execute(Db: TSqlDataBase);
var I: Integer;
begin
  // Trusted SQL contract: no COMMIT/ROLLBACK, ATTACH, VACUUM or
  // configuration PRAGMA. The manager is not an SQL sandbox.
  {$ifdef MM_NATIVE_TESTS}
  NotifyMigrationTestPoint(mtpBeforeStatements,0,Db);
  {$endif}
  for I := Low(FSql) to High(FSql) do
  begin
    Db.Execute(FSql[I]);
    Require(Db.TransactionActive,'Migration lost transaction');
    {$ifdef MM_NATIVE_TESTS}
    NotifyMigrationTestPoint(mtpAfterStatement,I+1,Db);
    {$endif}
  end;
  for I := Low(FChecks) to High(FChecks) do
    Require(Scalar(Db,FChecks[I])=1,'Migration postcondition failed');
  {$ifdef MM_NATIVE_TESTS}
  NotifyMigrationTestPoint(mtpAfterChecks,0,Db);
  {$endif}
end;

constructor TMigrationRegistry.Create(const Family: RawUtf8; ApplicationId,
  BaseVersion: Integer; const BaseManifest: RawUtf8);
begin
  inherited Create;
  Require(ValidToken(Family) and (Length(Family)<=80) and
    (ApplicationId>0) and (BaseVersion>0) and (BaseVersion<High(Integer)) and
    (BaseManifest<>''),'Invalid migration registry');
  FFamily := Family;
  FApplicationId := ApplicationId;
  FBaseVersion := BaseVersion;
  FBaseHash := Sha256(Frame('baseline-v1')+Frame(Family)+Frame(Num(ApplicationId))+
    Frame(Num(BaseVersion))+Frame(BaseManifest)+Frame(HISTORY_DDL));
end;

destructor TMigrationRegistry.Destroy;
var I: Integer;
begin
  for I := Low(FSteps) to High(FSteps) do FSteps[I].Free;
  inherited Destroy;
end;

function TMigrationRegistry.GetTargetVersion: Integer;
begin
  Result := FBaseVersion+Length(FSteps);
end;

function TMigrationRegistry.StepTo(Version: Integer): TDatabaseMigration;
begin
  Require((Version>FBaseVersion) and (Version<=TargetVersion),'Unknown migration step');
  Result := FSteps[Version-FBaseVersion-1];
end;

procedure TMigrationRegistry.Add(const Id: RawUtf8; FromVersion, ToVersion: Integer;
  const Statements, Checks: array of RawUtf8);
var I: Integer; Step: TDatabaseMigration;
begin
  Require(not FSealed,'Migration registry sealed');
  Require((FromVersion=TargetVersion) and (FromVersion<High(Integer)-1) and
    (ToVersion=FromVersion+1),'Migration version gap or downgrade');
  for I := Low(FSteps) to High(FSteps) do
    Require(FSteps[I].Id<>Id,'Duplicate migration id');
  Step := TDatabaseMigration.Create(FFamily,Id,FromVersion,ToVersion,Statements,Checks);
  try
    SetLength(FSteps,Length(FSteps)+1);
    FSteps[High(FSteps)] := Step;
  except
    Step.Free;
    raise;
  end;
end;

procedure TMigrationRegistry.Seal;
begin
  FSealed := True;
end;

function TMigrationRegistry.BaselineId(Version: Integer): RawUtf8;
begin
  Result := 'baseline-'+FFamily+'-'+Num(Version);
end;

function TMigrationRegistry.BaselineHash(Version: Integer): RawUtf8;
var V: Integer; Payload: RawUtf8;
begin
  Require((Version>=FBaseVersion) and (Version<=TargetVersion),'Unknown baseline version');
  Payload := Frame(FBaseHash)+Frame(Num(Version));
  for V := FBaseVersion+1 to Version do
    Payload := Payload+Frame(StepTo(V).DefinitionHash);
  Result := Sha256(Payload);
end;

constructor TDatabaseMigrationManager.Create(Db: TSqlDataBase; Registry: TMigrationRegistry;
  const BuildId: RawUtf8);
begin
  inherited Create;
  Require((Db<>nil) and (Registry<>nil) and ValidToken(BuildId),'Invalid migration context');
  Require(not Db.TransactionActive,'Unexpected migration transaction');
  FDb := Db;
  FRegistry := Registry;
  FBuild := BuildId;
  FRegistry.Seal;
end;

procedure TDatabaseMigrationManager.BeginWrite;
begin
  // mORMot TransactionBegin would discard a pre-existing transaction.
  Require(not FDb.TransactionActive,'Unexpected migration transaction');
  Require(Scalar(FDb,'PRAGMA foreign_keys')=1,'Migration requires foreign keys');
  Require(Scalar(FDb,'PRAGMA synchronous')=2,'Migration requires synchronous FULL');
  FDb.TransactionBegin(tbImmediate);
  Require(FDb.TransactionActive,'Migration transaction unavailable');
end;

procedure TDatabaseMigrationManager.FinishWrite;
begin
  Require(FDb.TransactionActive,'Migration transaction missing');
  FDb.Commit;
  Require(not FDb.TransactionActive,'Migration commit incomplete');
end;

procedure TDatabaseMigrationManager.CheckIntegrity;
var Integrity: RawUtf8;
begin
  FDb.Execute('PRAGMA main.integrity_check',Integrity);
  Require(Integrity='ok','Migration integrity check failed');
  Require(Scalar(FDb,'SELECT count(*) FROM pragma_foreign_key_check')=0,
    'Migration foreign key check failed');
end;

procedure TDatabaseMigrationManager.ValidateHistory(Current: Integer);
var R: TSqlRequest; Code, V, Previous: Integer; Id, Hash, ExpectedId, ExpectedHash: RawUtf8;
    Stamp, Build, Sql: RawUtf8; Step: TDatabaseMigration;
begin
  // One STRICT table, one UNIQUE autoindex, no extra objects.
  Require(Scalar(FDb,'SELECT count(*) FROM main.sqlite_schema WHERE '+
    'tbl_name COLLATE NOCASE=''SchemaMigration''')=2,'Invalid migration history objects');
  Sql := 'SELECT sql FROM main.sqlite_schema WHERE type=''table'' AND name=''SchemaMigration''';
  try
    R.Prepare(FDb.DB,Sql);
    Require((R.Step=SQLITE_ROW) and (R.FieldBlob(0)=HISTORY_DDL),
      'Invalid migration history schema');
  finally R.Close; end;
  Sql := 'SELECT ToVersion,FromVersion,MigrationId,DefinitionHash,AppliedAtUtc,DurationMs,BuildId '+
    'FROM main.SchemaMigration ORDER BY ToVersion';
  Previous := -1;
  try
    R.Prepare(FDb.DB,Sql);
    repeat
      Code := R.Step;
      if Code=SQLITE_DONE then Break;
      Require(Code=SQLITE_ROW,'Cannot read migration history');
      Require((R.FieldType(0)=SQLITE_INTEGER) and (R.FieldType(1)=SQLITE_INTEGER) and
        (R.FieldType(2)=SQLITE_TEXT) and (R.FieldType(3)=SQLITE_TEXT) and
        (R.FieldType(4)=SQLITE_TEXT) and (R.FieldType(5)=SQLITE_INTEGER) and
        (R.FieldType(6)=SQLITE_TEXT),'Invalid migration history types');
      Require((R.FieldInt(0)>=FRegistry.FBaseVersion) and (R.FieldInt(0)<=Current),
        'Invalid migration history version');
      V := R.FieldInt(0);
      Id := RawUtf8(R.FieldBlob(2));
      Hash := RawUtf8(R.FieldBlob(3));
      Stamp := RawUtf8(R.FieldBlob(4));
      Build := RawUtf8(R.FieldBlob(6));
      Require(ValidTimestamp(Stamp) and
        (R.FieldInt(5)>=0) and ValidToken(Build),'Invalid migration history metadata');
      if Previous=-1 then
      begin
        Require(R.FieldInt(1)=V,'Migration baseline missing');
        ExpectedId := FRegistry.BaselineId(V);
        ExpectedHash := FRegistry.BaselineHash(V);
      end
      else
      begin
        Require((V=Previous+1) and (R.FieldInt(1)=Previous),'Migration history gap');
        Step := FRegistry.StepTo(V);
        ExpectedId := Step.Id;
        ExpectedHash := Step.DefinitionHash;
      end;
      Require((Id=ExpectedId) and (Hash=ExpectedHash),'Migration history checksum mismatch');
      Previous := V;
    until False;
  finally R.Close; end;
  Require(Previous=Current,'Migration history/version mismatch');
end;

function TDatabaseMigrationManager.Inspect: TMigrationStatus;
var Version: Int64;
begin
  Require(Scalar(FDb,'PRAGMA application_id')=FRegistry.FApplicationId,'Wrong migration database family');
  Version := Scalar(FDb,'PRAGMA user_version');
  Require((Version>=FRegistry.FBaseVersion) and (Version<=FRegistry.TargetVersion),
    'Unsupported migration database version');
  Result.CurrentVersion := Version;
  Result.TargetVersion := FRegistry.TargetVersion;
  Result.Pending := Result.TargetVersion-Result.CurrentVersion;
  Result.HasHistory := Scalar(FDb,'SELECT count(*) FROM main.sqlite_schema WHERE '+
    'name COLLATE NOCASE=''SchemaMigration''')<>0;
  if Result.HasHistory then ValidateHistory(Result.CurrentVersion);
end;

function TDatabaseMigrationManager.StatusJson: RawUtf8;
var S: TMigrationStatus; V: Integer; Step: TDatabaseMigration; State: RawUtf8;
begin
  S := Inspect;
  if S.HasHistory then State := 'true' else State := 'false';
  Result := '{"family":"'+FRegistry.FFamily+'","currentVersion":'+Num(S.CurrentVersion)+
    ',"targetVersion":'+Num(S.TargetVersion)+',"hasHistory":'+State+
    ',"pending":'+Num(S.Pending)+',"migrations":[';
  for V := S.CurrentVersion+1 to S.TargetVersion do
  begin
    if V>S.CurrentVersion+1 then Result := Result+',';
    Step := FRegistry.StepTo(V);
    Result := Result+'{"id":"'+Step.Id+'","from":'+Num(Step.FromVersion)+
      ',"to":'+Num(Step.ToVersion)+',"sha256":"'+Step.DefinitionHash+'"}';
  end;
  Result := Result+']}';
end;

function TDatabaseMigrationManager.HistoryJson: RawUtf8;
var S: TMigrationStatus; R: TSqlRequest; Code: Integer; First: Boolean;
const Sql: RawUtf8 = 'SELECT ToVersion,FromVersion,MigrationId,DefinitionHash,'+
  'AppliedAtUtc,DurationMs,BuildId FROM main.SchemaMigration ORDER BY ToVersion';
begin
  S := Inspect;
  Result := '{"history":[';
  First := True;
  if S.HasHistory then
  try
    R.Prepare(FDb.DB,Sql);
    repeat
      Code := R.Step;
      if Code=SQLITE_DONE then Break;
      Require(Code=SQLITE_ROW,'Cannot read migration history');
      if not First then Result := Result+',';
      First := False;
      // Inspect already validated all tokens, hashes and timestamps.
      Result := Result+'{"id":"'+RawUtf8(R.FieldBlob(2))+'","from":'+Num(R.FieldInt(1))+
        ',"to":'+Num(R.FieldInt(0))+',"sha256":"'+RawUtf8(R.FieldBlob(3))+
        '","appliedAtUtc":"'+RawUtf8(R.FieldBlob(4))+'","durationMs":'+Num(R.FieldInt(5))+
        ',"buildId":"'+RawUtf8(R.FieldBlob(6))+'"}';
    until False;
  finally R.Close; end;
  Result := Result+']}';
end;

function TDatabaseMigrationManager.ReadReport: TDatabaseMigrationReport;
var S: TMigrationStatus; R: TSqlRequest; Code, V, N: Integer;
    Step: TDatabaseMigration;
const Sql: RawUtf8 = 'SELECT ToVersion,FromVersion,MigrationId,DefinitionHash,'+
  'AppliedAtUtc,DurationMs,BuildId FROM main.SchemaMigration ORDER BY ToVersion';
begin
  Result := Default(TDatabaseMigrationReport);
  S := Inspect;
  Result.CurrentVersion := S.CurrentVersion;
  Result.TargetVersion := S.TargetVersion;
  Result.Pending := S.Pending;
  Result.HasHistory := S.HasHistory;
  SetLength(Result.Steps,S.Pending);
  for V := S.CurrentVersion+1 to S.TargetVersion do
  begin
    Step := FRegistry.StepTo(V);
    N := V-S.CurrentVersion-1;
    Result.Steps[N].Id := string(Step.Id);
    Result.Steps[N].DefinitionHash := string(Step.DefinitionHash);
    Result.Steps[N].FromVersion := Step.FromVersion;
    Result.Steps[N].ToVersion := Step.ToVersion;
  end;
  if not S.HasHistory then Exit;
  // Inspect verified a linear chain; length is bounded by the registry.
  SetLength(Result.History,S.CurrentVersion-FRegistry.FBaseVersion+1);
  N := 0;
  FillChar(R,SizeOf(R),0);
  try
    R.Prepare(FDb.DB,Sql);
    repeat
      Code := R.Step;
      if Code=SQLITE_DONE then Break;
      Require((Code=SQLITE_ROW) and (N<Length(Result.History)),'Cannot read migration report');
      Result.History[N].Step.ToVersion := R.FieldInt(0);
      Result.History[N].Step.FromVersion := R.FieldInt(1);
      Result.History[N].Step.Id := string(R.FieldS(2));
      Result.History[N].Step.DefinitionHash := string(R.FieldS(3));
      Result.History[N].AppliedAtUtc := string(R.FieldS(4));
      Result.History[N].DurationMs := R.FieldInt(5);
      Result.History[N].BuildId := string(R.FieldS(6));
      Inc(N);
    until False;
  finally R.Close; end;
  SetLength(Result.History,N);
end;

procedure TDatabaseMigrationManager.RecordSuccess(const Id, Hash: RawUtf8;
  FromVersion, ToVersion: Integer; Duration: Int64);
const Sql: RawUtf8 = 'INSERT INTO main.SchemaMigration '+
  '(ToVersion,FromVersion,MigrationId,DefinitionHash,AppliedAtUtc,DurationMs,BuildId) '+
  'VALUES(?,?,?,?,strftime(''%Y-%m-%dT%H:%M:%fZ'',''now''),?,?)';
var R: TSqlRequest;
begin
  try
    R.Prepare(FDb.DB,Sql);
    R.Bind(1,Int64(ToVersion));
    R.Bind(2,Int64(FromVersion));
    R.Bind(3,Id);
    R.Bind(4,Hash);
    R.Bind(5,Duration);
    R.Bind(6,FBuild);
    Require(R.Step=SQLITE_DONE,'Cannot record migration');
  finally R.Close; end;
end;

procedure TDatabaseMigrationManager.Baseline;
var S: TMigrationStatus; Started: QWord;
begin
  BeginWrite;
  try
    S := Inspect;
    if not S.HasHistory then
    begin
      Started := GetTickCount64;
      CheckIntegrity;
      FDb.Execute(HISTORY_DDL);
      RecordSuccess(FRegistry.BaselineId(S.CurrentVersion),
        FRegistry.BaselineHash(S.CurrentVersion),S.CurrentVersion,S.CurrentVersion,
        Int64(GetTickCount64-Started));
      ValidateHistory(S.CurrentVersion);
    end;
    FinishWrite;
  except
    if FDb.TransactionActive then FDb.RollBack;
    raise;
  end;
end;

procedure TDatabaseMigrationManager.Apply;
var S: TMigrationStatus; Step: TDatabaseMigration; Started: QWord; Done: Boolean;
begin
  repeat
    {$ifdef MM_NATIVE_TESTS}
    NotifyMigrationTestPoint(mtpBeforeBegin,0,FDb);
    {$endif}
    BeginWrite;
    try
      {$ifdef MM_NATIVE_TESTS}
      NotifyMigrationTestPoint(mtpAfterBegin,0,FDb);
      {$endif}
      S := Inspect;
      Require(S.HasHistory,'Explicit migration baseline required');
      {$ifdef MM_NATIVE_TESTS}
      NotifyMigrationTestPoint(mtpAfterInspect,0,FDb);
      {$endif}
      Done := S.Pending=0;
      if not Done then
      begin
        Started := GetTickCount64;
        Step := FRegistry.StepTo(S.CurrentVersion+1);
        Step.Execute(FDb);
        {$ifdef MM_NATIVE_TESTS}
        Require(not FailMigrationCommit,'Injected migration commit failure');
        {$endif}
        CheckIntegrity;
        {$ifdef MM_NATIVE_TESTS}
        NotifyMigrationTestPoint(mtpAfterValidation,0,FDb);
        {$endif}
        RecordSuccess(Step.Id,Step.DefinitionHash,Step.FromVersion,Step.ToVersion,
          Int64(GetTickCount64-Started));
        {$ifdef MM_NATIVE_TESTS}
        NotifyMigrationTestPoint(mtpAfterLedger,0,FDb);
        {$endif}
        FDb.Execute('PRAGMA user_version='+Num(Step.ToVersion));
        {$ifdef MM_NATIVE_TESTS}
        NotifyMigrationTestPoint(mtpAfterVersion,0,FDb);
        {$endif}
        S := Inspect;
        Require(S.CurrentVersion=Step.ToVersion,'Migration version not updated');
        {$ifdef MM_NATIVE_TESTS}
        NotifyMigrationTestPoint(mtpBeforeCommit,0,FDb);
        {$endif}
      end;
      FinishWrite;
      {$ifdef MM_NATIVE_TESTS}
      if not Done then
        NotifyMigrationTestPoint(mtpAfterCommit,0,FDb)
      else
        NotifyMigrationTestPoint(mtpAfterIdleCommit,0,FDb);
      {$endif}
    except
      if FDb.TransactionActive then FDb.RollBack;
      raise;
    end;
  until Done;
end;

end.
