{ Versioned migration coordinator, independent of concrete persistence.
  Borrowed backend and registry; caller owns lease, backups and schema validation.
  Reviewed SQL definitions, never untrusted user input. }
unit mormot.ext.migration;

{$mode delphi}{$H+}

interface

uses mormot.core.base, mormot.ext.migration.backend, mormot.ext.migration.types;

{$ifdef MM_NATIVE_TESTS}
type
  TMigrationTestPoint = (mtpBeforeStatements, mtpAfterStatement,
    mtpAfterValidation, mtpAfterLedger, mtpAfterVersion, mtpBeforeCommit,
    mtpAfterCommit, mtpBeforeBegin, mtpAfterBegin, mtpAfterInspect,
    mtpAfterChecks, mtpAfterIdleCommit);
  // Synchronous instance-local test probe; no SQL or mutation in callback.
  TMigrationTestProbe = procedure(Point: TMigrationTestPoint;
    StatementNumber: Integer; InTransaction: Boolean);

{$endif}

type
  /// Immutable definition, owned by the registry.
  TDatabaseMigration = class
  private
    FId, FHash: RawUtf8;
    FFrom, FTo: Integer;
    FSql, FChecks: array of RawUtf8;
    constructor Create(const Family, Id: RawUtf8; FromVersion, ToVersion: Integer;
      const Statements, Checks: array of RawUtf8);
  public
    property Id: RawUtf8 read FId;
    property DefinitionHash: RawUtf8 read FHash;
    property FromVersion: Integer read FFrom;
    property ToVersion: Integer read FTo;
  end;

  /// Linear chain for one family. Immutable after Seal.
  TMigrationRegistry = class
  private
    FFamily, FBaseHash, FLedgerIdentity: RawUtf8;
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
      const BaseManifest, LedgerIdentity: RawUtf8);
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

  /// Coordinates transactions and ledger. Borrowed backend and registry must
  /// outlive the manager; no concurrent sharing of the connection.
  TDatabaseMigrationManager = class
  private
    FBackend: TMigrationBackend;
    FRegistry: TMigrationRegistry;
    FBuild: RawUtf8;
    procedure BeginWrite;
    procedure FinishWrite;
    procedure ExecuteStep(Step: TDatabaseMigration);
    {$ifdef MM_NATIVE_TESTS}
    FTestProbe: TMigrationTestProbe;
    FFailCommit: Boolean;
    procedure NotifyMigrationTestPoint(Point: TMigrationTestPoint; StatementNumber: Integer);
    {$endif}
    procedure ValidateHistory(Current: Integer);
    procedure RecordSuccess(const Id, Hash: RawUtf8; FromVersion, ToVersion: Integer;
      Duration: Int64);
  public
    constructor Create(Backend: TMigrationBackend; Registry: TMigrationRegistry; const BuildId: RawUtf8);
    {$ifdef MM_NATIVE_TESTS}
    procedure SetMigrationTestProbe(Probe: TMigrationTestProbe);
    procedure SetMigrationCommitTestFailure(Enabled: Boolean);
    {$endif}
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

implementation

uses SysUtils, mormot.crypt.core;

{$ifdef MM_NATIVE_TESTS}
procedure TDatabaseMigrationManager.SetMigrationTestProbe(Probe: TMigrationTestProbe);
begin
  FTestProbe := Probe;
end;

procedure TDatabaseMigrationManager.SetMigrationCommitTestFailure(Enabled: Boolean);
begin
  FFailCommit := Enabled;
end;

procedure TDatabaseMigrationManager.NotifyMigrationTestPoint(Point: TMigrationTestPoint;
  StatementNumber: Integer);
begin
  if Assigned(FTestProbe) then
    FTestProbe(Point,StatementNumber,FBackend.TransactionActive);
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

procedure TDatabaseMigrationManager.ExecuteStep(Step: TDatabaseMigration);
var I: Integer;
begin
  // Trusted SQL contract: no COMMIT/ROLLBACK, ATTACH, VACUUM or
  // backend configuration changes. The manager is not an SQL sandbox.
  {$ifdef MM_NATIVE_TESTS}
  NotifyMigrationTestPoint(mtpBeforeStatements,0);
  {$endif}
  for I := Low(Step.FSql) to High(Step.FSql) do
  begin
    FBackend.ExecuteStatement(Step.FSql[I]);
    Require(FBackend.TransactionActive,'Migration lost transaction');
    {$ifdef MM_NATIVE_TESTS}
    NotifyMigrationTestPoint(mtpAfterStatement,I+1);
    {$endif}
  end;
  for I := Low(Step.FChecks) to High(Step.FChecks) do
    Require(FBackend.CheckStatement(Step.FChecks[I])=1,'Migration postcondition failed');
  {$ifdef MM_NATIVE_TESTS}
  NotifyMigrationTestPoint(mtpAfterChecks,0);
  {$endif}
end;

constructor TMigrationRegistry.Create(const Family: RawUtf8; ApplicationId,
  BaseVersion: Integer; const BaseManifest, LedgerIdentity: RawUtf8);
begin
  inherited Create;
  Require(ValidToken(Family) and (Length(Family)<=80) and
    (ApplicationId>0) and (BaseVersion>0) and (BaseVersion<High(Integer)) and
    (BaseManifest<>'') and (LedgerIdentity<>''),'Invalid migration registry');
  FFamily := Family;
  FLedgerIdentity := LedgerIdentity;
  FApplicationId := ApplicationId;
  FBaseVersion := BaseVersion;
  FBaseHash := Sha256(Frame('baseline-v1')+Frame(Family)+Frame(Num(ApplicationId))+
    Frame(Num(BaseVersion))+Frame(BaseManifest)+Frame(FLedgerIdentity));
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

constructor TDatabaseMigrationManager.Create(Backend: TMigrationBackend;
  Registry: TMigrationRegistry; const BuildId: RawUtf8);
begin
  inherited Create;
  Require((Backend<>nil) and (Registry<>nil) and ValidToken(BuildId),'Invalid migration context');
  Require(not Backend.TransactionActive,'Unexpected migration transaction');
  Require(Backend.LedgerIdentity=Registry.FLedgerIdentity,'Migration ledger identity mismatch');
  FBackend := Backend;
  FRegistry := Registry;
  FBuild := BuildId;
  FRegistry.Seal;
end;

procedure TDatabaseMigrationManager.BeginWrite;
begin
  Require(not FBackend.TransactionActive,'Unexpected migration transaction');
  FBackend.BeginWrite;
  Require(FBackend.TransactionActive,'Migration transaction unavailable');
end;

procedure TDatabaseMigrationManager.FinishWrite;
begin
  Require(FBackend.TransactionActive,'Migration transaction missing');
  FBackend.CommitWrite;
  Require(not FBackend.TransactionActive,'Migration commit incomplete');
end;

procedure TDatabaseMigrationManager.ValidateHistory(Current: Integer);
var Reader: TMigrationHistoryReader; Row: TMigrationLedgerRow;
    V, Previous: Integer; ExpectedId, ExpectedHash: RawUtf8;
    Step: TDatabaseMigration;
begin
  FBackend.ValidateHistorySchema;
  Previous := -1;
  Reader := FBackend.OpenHistory;
  try
    while Reader.Next(Row) do
    begin
      Require((Row.ToVersion>=FRegistry.FBaseVersion) and (Row.ToVersion<=Current),
        'Invalid migration history version');
      V := Row.ToVersion;
      Require(ValidTimestamp(Row.AppliedAtUtc) and
        (Row.DurationMs>=0) and ValidToken(Row.BuildId),'Invalid migration history metadata');
      if Previous=-1 then
      begin
        Require(Row.FromVersion=V,'Migration baseline missing');
        ExpectedId := FRegistry.BaselineId(V);
        ExpectedHash := FRegistry.BaselineHash(V);
      end
      else
      begin
        Require((V=Previous+1) and (Row.FromVersion=Previous),'Migration history gap');
        Step := FRegistry.StepTo(V);
        ExpectedId := Step.Id;
        ExpectedHash := Step.DefinitionHash;
      end;
      Require((Row.Id=ExpectedId) and (Row.DefinitionHash=ExpectedHash),
        'Migration history checksum mismatch');
      Previous := V;
    end;
  finally Reader.Free; end;
  Require(Previous=Current,'Migration history/version mismatch');
end;

function TDatabaseMigrationManager.Inspect: TMigrationStatus;
var Version: Int64;
begin
  Require(FBackend.ApplicationId=FRegistry.FApplicationId,'Wrong migration database family');
  Version := FBackend.CurrentVersion;
  Require((Version>=FRegistry.FBaseVersion) and (Version<=FRegistry.TargetVersion),
    'Unsupported migration database version');
  Result.CurrentVersion := Version;
  Result.TargetVersion := FRegistry.TargetVersion;
  Result.Pending := Result.TargetVersion-Result.CurrentVersion;
  Result.HasHistory := FBackend.HasHistory;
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
var S: TMigrationStatus; Reader: TMigrationHistoryReader; Row: TMigrationLedgerRow;
    First: Boolean;
begin
  S := Inspect;
  Result := '{"history":[';
  First := True;
  if S.HasHistory then
  begin
    Reader := FBackend.OpenHistory;
    try
      while Reader.Next(Row) do
      begin
        if not First then Result := Result+',';
        First := False;
        Result := Result+'{"id":"'+Row.Id+'","from":'+Num(Row.FromVersion)+
          ',"to":'+Num(Row.ToVersion)+',"sha256":"'+Row.DefinitionHash+
          '","appliedAtUtc":"'+Row.AppliedAtUtc+'","durationMs":'+Num(Row.DurationMs)+
          ',"buildId":"'+Row.BuildId+'"}';
      end;
    finally Reader.Free; end;
  end;
  Result := Result+']}';
end;

function TDatabaseMigrationManager.ReadReport: TDatabaseMigrationReport;
var S: TMigrationStatus; Reader: TMigrationHistoryReader; Row: TMigrationLedgerRow;
    V, N: Integer; Step: TDatabaseMigration;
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
  Reader := FBackend.OpenHistory;
  try
    while Reader.Next(Row) do
    begin
      Require(N<Length(Result.History),'Cannot read migration report');
      Result.History[N].Step.ToVersion := Row.ToVersion;
      Result.History[N].Step.FromVersion := Row.FromVersion;
      Result.History[N].Step.Id := string(Row.Id);
      Result.History[N].Step.DefinitionHash := string(Row.DefinitionHash);
      Result.History[N].AppliedAtUtc := string(Row.AppliedAtUtc);
      Result.History[N].DurationMs := Row.DurationMs;
      Result.History[N].BuildId := string(Row.BuildId);
      Inc(N);
    end;
  finally Reader.Free; end;
  SetLength(Result.History,N);
end;

procedure TDatabaseMigrationManager.RecordSuccess(const Id, Hash: RawUtf8;
  FromVersion, ToVersion: Integer; Duration: Int64);
begin
  FBackend.RecordSuccess(Id,Hash,FBuild,FromVersion,ToVersion,Duration);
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
      FBackend.CheckIntegrity;
      FBackend.CreateHistory;
      RecordSuccess(FRegistry.BaselineId(S.CurrentVersion),
        FRegistry.BaselineHash(S.CurrentVersion),S.CurrentVersion,S.CurrentVersion,
        Int64(GetTickCount64-Started));
      ValidateHistory(S.CurrentVersion);
    end;
    FinishWrite;
  except
    if FBackend.TransactionActive then FBackend.RollbackWrite;
    raise;
  end;
end;

procedure TDatabaseMigrationManager.Apply;
var S: TMigrationStatus; Step: TDatabaseMigration; Started: QWord; Done: Boolean;
begin
  repeat
    {$ifdef MM_NATIVE_TESTS}
    NotifyMigrationTestPoint(mtpBeforeBegin,0);
    {$endif}
    BeginWrite;
    try
      {$ifdef MM_NATIVE_TESTS}
      NotifyMigrationTestPoint(mtpAfterBegin,0);
      {$endif}
      S := Inspect;
      Require(S.HasHistory,'Explicit migration baseline required');
      {$ifdef MM_NATIVE_TESTS}
      NotifyMigrationTestPoint(mtpAfterInspect,0);
      {$endif}
      Done := S.Pending=0;
      if not Done then
      begin
        Started := GetTickCount64;
        Step := FRegistry.StepTo(S.CurrentVersion+1);
        ExecuteStep(Step);
        {$ifdef MM_NATIVE_TESTS}
        Require(not FFailCommit,'Injected migration commit failure');
        {$endif}
        FBackend.CheckIntegrity;
        {$ifdef MM_NATIVE_TESTS}
        NotifyMigrationTestPoint(mtpAfterValidation,0);
        {$endif}
        RecordSuccess(Step.Id,Step.DefinitionHash,Step.FromVersion,Step.ToVersion,
          Int64(GetTickCount64-Started));
        {$ifdef MM_NATIVE_TESTS}
        NotifyMigrationTestPoint(mtpAfterLedger,0);
        {$endif}
        FBackend.SetVersion(Step.ToVersion);
        {$ifdef MM_NATIVE_TESTS}
        NotifyMigrationTestPoint(mtpAfterVersion,0);
        {$endif}
        S := Inspect;
        Require(S.CurrentVersion=Step.ToVersion,'Migration version not updated');
        {$ifdef MM_NATIVE_TESTS}
        NotifyMigrationTestPoint(mtpBeforeCommit,0);
        {$endif}
      end;
      FinishWrite;
      {$ifdef MM_NATIVE_TESTS}
      if not Done then
        NotifyMigrationTestPoint(mtpAfterCommit,0)
      else
        NotifyMigrationTestPoint(mtpAfterIdleCommit,0);
      {$endif}
    except
      if FBackend.TransactionActive then FBackend.RollbackWrite;
      raise;
    end;
  until Done;
end;

end.
