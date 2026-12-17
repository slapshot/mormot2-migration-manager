{ Native versioned migration tests on synthetic SQLite fixtures only. }
unit mmigration.tests.native;

{$mode delphi}{$H+}

interface

uses mormot.core.test;

type
  TMigrationManagerTests = class(TSynTestCase)
  published
    /// Baseline, two ordered upgrades, replay and ledger verification.
    procedure UpgradeAndRetry;
    procedure TypedInspection;
    /// A failed postcondition rolls back DDL, data, ledger and version.
    procedure AtomicFailure;
    /// Each guard starts from a valid, independent fixture.
    procedure RejectDefinitionDrift;
    procedure RejectUnsupportedVersion;
    procedure RejectWrongFamily;
    /// Reject gaps, duplicate IDs and active transactions.
    procedure RejectRegistryErrors;
    /// Current-schema baseline equivalent to a verified upgrade.
    procedure BaselineAtCurrent;
  end;

implementation

uses SysUtils, mormot.core.base, mormot.db.raw.sqlite3, mormot.ext.migration, mormot.ext.migration.sqlite,
  mormot.ext.migration.types;

const AppId = 1234567;

/// Private fixture configured according to manager contract.
function NewFixture: TSqlDataBase;
begin
  Result := TSqlDataBase.Create(':memory:');
  try
    Result.UseCache := False;
    Result.Execute('PRAGMA foreign_keys=ON');
    Result.Execute('PRAGMA synchronous=FULL');
    Result.Execute('PRAGMA application_id=1234567');
    Result.Execute('PRAGMA user_version=1');
    Result.Execute('CREATE TABLE Item(ID INTEGER PRIMARY KEY,Name TEXT NOT NULL)');
    Result.Execute('INSERT INTO Item VALUES(1,''one'')');
  except
    Result.Free;
    raise;
  end;
end;

function NewRegistry: TSqliteMigrationRegistry;
begin
  Result := TSqliteMigrationRegistry.Create('fixture',AppId,1,'fixture-base-v1');
end;

procedure TMigrationManagerTests.UpgradeAndRetry;
var Db: TSqlDataBase; R: TSqliteMigrationRegistry; M: TSqliteMigrationManager;
    S: TMigrationStatus; N: Int64;
begin
  Db := NewFixture;
  try
    R := NewRegistry;
    try
      R.Add('add-score',1,2,['ALTER TABLE Item ADD COLUMN Score INTEGER NOT NULL DEFAULT 0',
        'UPDATE Item SET Score=7'],['SELECT count(*)=1 FROM Item WHERE Score=7']);
      R.Add('add-index',2,3,['CREATE INDEX IX_Item_Score ON Item(Score)'],
        ['SELECT count(*)=1 FROM sqlite_schema WHERE name=''IX_Item_Score''']);
      M := TSqliteMigrationManager.Create(Db,R,'test');
      try
        S := M.Inspect;
        Check(not S.HasHistory);
        CheckEqual(S.Pending,2);
        Check(Pos('add-score',M.StatusJson)>0);
        Db.Execute('SELECT count(*) FROM sqlite_schema WHERE name=''SchemaMigration''',N);
        CheckEqual(N,0,'Status does not create ledger');
        Check(not S.HasHistory,'Explicit baseline still required');
        M.Baseline;
        M.Baseline;
        Db.Execute('SELECT count(*) FROM SchemaMigration',N);
        CheckEqual(N,1);
        M.Apply;
        M.Apply;
        S := M.Inspect;
        Check(S.HasHistory);
        CheckEqual(S.CurrentVersion,3);
        CheckEqual(S.Pending,0);
        Db.Execute('SELECT count(*) FROM SchemaMigration',N);
        CheckEqual(N,3);
        Db.Execute('SELECT Score FROM Item WHERE ID=1',N);
        CheckEqual(N,7);
      finally M.Free; end;
    finally R.Free; end;
  finally Db.Free; end;
end;

procedure TMigrationManagerTests.TypedInspection;
var Db: TSqlDataBase; R: TSqliteMigrationRegistry; M: TSqliteMigrationManager;
    Report: TDatabaseMigrationReport; Denied: Boolean; N: Int64;
begin
  Db := NewFixture;
  try
    R := NewRegistry;
    try
      R.Add('add-score',1,2,['ALTER TABLE Item ADD COLUMN Score INTEGER'],['SELECT 1']);
      M := TSqliteMigrationManager.Create(Db,R,'test');
      try
        Report := M.ReadReport;
        CheckEqual(Report.CurrentVersion,1);
        CheckEqual(Report.TargetVersion,2);
        CheckEqual(Report.Pending,1);
        Check(not Report.HasHistory);
        CheckEqual(Length(Report.History),0);
        if CheckEqual(Length(Report.Steps),1) then
        begin
          CheckEqual(Report.Steps[0].Id,'add-score');
          CheckEqual(Report.Steps[0].FromVersion,1);
          CheckEqual(Report.Steps[0].ToVersion,2);
          CheckEqual(Length(Report.Steps[0].DefinitionHash),64);
        end;
        Db.Execute('SELECT count(*) FROM sqlite_schema WHERE name=''SchemaMigration''',N);
        CheckEqual(N,0,'ReadReport is non-mutating');
        M.Baseline;
        Report := M.ReadReport;
        Check(Report.HasHistory);
        if CheckEqual(Length(Report.History),1) then
          CheckEqual(Report.History[0].Step.Id,'baseline-fixture-1');
        M.Apply;
        Report := M.ReadReport;
        CheckEqual(Report.CurrentVersion,2);
        CheckEqual(Report.Pending,0);
        CheckEqual(Length(Report.Steps),0);
        if CheckEqual(Length(Report.History),2) then
        begin
          CheckEqual(Report.History[1].Step.Id,'add-score');
          CheckEqual(Report.History[1].BuildId,'test');
          Check(Report.History[1].AppliedAtUtc<>'');
          Check(Report.History[1].DurationMs>=0);
        end;
        Db.Execute('UPDATE SchemaMigration SET DefinitionHash=''tampered'' WHERE ToVersion=2');
        Denied := False;
        try Report := M.ReadReport; except on E: Exception do Denied := True; end;
        Check(Denied,'Typed report checks ledger');
      finally M.Free; end;
    finally R.Free; end;
  finally Db.Free; end;
end;

procedure TMigrationManagerTests.AtomicFailure;
var Db: TSqlDataBase; R: TSqliteMigrationRegistry; M: TSqliteMigrationManager;
    Denied: Boolean; S: TMigrationStatus; N: Int64;
begin
  Db := NewFixture;
  try
    R := NewRegistry;
    try
      R.Add('failed',1,2,['ALTER TABLE Item ADD COLUMN Score INTEGER',
        'UPDATE Item SET Name=''changed'''],['SELECT 0']);
      M := TSqliteMigrationManager.Create(Db,R,'test');
      try
        M.Baseline;
        Denied := False;
        try M.Apply; except on E: Exception do Denied := True; end;
        Check(Denied,'Failed postcondition rejected');
        Check(not Db.TransactionActive);
        S := M.Inspect;
        CheckEqual(S.CurrentVersion,1);
        Db.Execute('SELECT count(*) FROM SchemaMigration',N);
        CheckEqual(N,1);
        Db.Execute('SELECT count(*) FROM pragma_table_info(''Item'') WHERE name=''Score''',N);
        CheckEqual(N,0,'DDL rolled back');
        Db.Execute('SELECT count(*) FROM Item WHERE Name=''one''',N);
        CheckEqual(N,1,'Data rolled back');
      finally M.Free; end;
    finally R.Free; end;
  finally Db.Free; end;
end;

procedure ExpectInspectError(Test: TSynTestCase; M: TSqliteMigrationManager;
  const Expected: string);
var S: TMigrationStatus; Actual: string;
begin
  Actual := '';
  try
    S := M.Inspect;
  except
    on E: Exception do Actual := E.Message;
  end;
  Test.CheckEqual(Actual, Expected, 'inspect rejection reason');
end;

procedure TMigrationManagerTests.RejectDefinitionDrift;
var Db: TSqlDataBase; R: TSqliteMigrationRegistry; M: TSqliteMigrationManager;
    S: TMigrationStatus;
begin
  Db := NewFixture;
  try
    R := NewRegistry;
    try
      R.Add('change',1,2,['UPDATE Item SET Name=''two'''],['SELECT 1']);
      M := TSqliteMigrationManager.Create(Db,R,'test');
      try
        M.Baseline;
        M.Apply;
        S := M.Inspect;
        CheckEqual(S.CurrentVersion,2);
        Check(S.HasHistory);
        CheckEqual(S.Pending,0);
      finally M.Free; end;
    finally R.Free; end;
    R := NewRegistry;
    try
      R.Add('change',1,2,['UPDATE Item SET Name=''three'''],['SELECT 1']);
      M := TSqliteMigrationManager.Create(Db,R,'test');
      try
        ExpectInspectError(Self,M,'Migration history checksum mismatch');
      finally M.Free; end;
    finally R.Free; end;
  finally Db.Free; end;
end;

procedure TMigrationManagerTests.RejectUnsupportedVersion;
var Db: TSqlDataBase; R: TSqliteMigrationRegistry; M: TSqliteMigrationManager;
    S: TMigrationStatus;
begin
  Db := NewFixture;
  try
    R := NewRegistry;
    try
      R.Add('change',1,2,['SELECT 1'],['SELECT 1']);
      M := TSqliteMigrationManager.Create(Db,R,'test');
      try
        S := M.Inspect;
        CheckEqual(S.CurrentVersion,1);
        Check(not S.HasHistory);
        Db.Execute('PRAGMA user_version=0');
        ExpectInspectError(Self,M,'Unsupported migration database version');
        Db.Execute('PRAGMA user_version=1');
        S := M.Inspect;
        CheckEqual(S.CurrentVersion,1);
        Db.Execute('PRAGMA user_version=3');
        ExpectInspectError(Self,M,'Unsupported migration database version');
        Db.Execute('PRAGMA user_version=1');
        S := M.Inspect;
        CheckEqual(S.CurrentVersion,1);
      finally M.Free; end;
    finally R.Free; end;
  finally Db.Free; end;
end;

procedure TMigrationManagerTests.RejectWrongFamily;
var Db: TSqlDataBase; R: TSqliteMigrationRegistry; M: TSqliteMigrationManager;
    S: TMigrationStatus;
begin
  Db := NewFixture;
  try
    R := NewRegistry;
    try
      R.Add('change',1,2,['SELECT 1'],['SELECT 1']);
      M := TSqliteMigrationManager.Create(Db,R,'test');
      try
        S := M.Inspect;
        CheckEqual(S.CurrentVersion,1);
        Check(not S.HasHistory);
        Db.Execute('PRAGMA application_id=123');
        ExpectInspectError(Self,M,'Wrong migration database family');
        Db.Execute('PRAGMA application_id=1234567');
        S := M.Inspect;
        CheckEqual(S.CurrentVersion,1);
      finally M.Free; end;
    finally R.Free; end;
  finally Db.Free; end;
end;

procedure TMigrationManagerTests.RejectRegistryErrors;
var Db: TSqlDataBase; R: TSqliteMigrationRegistry; M: TSqliteMigrationManager;
    Denied: Boolean;
begin
  Db := NewFixture;
  try
    R := NewRegistry;
    try
      Denied := False;
      try R.Add('gap',2,3,['SELECT 1'],['SELECT 1']);
      except on E: Exception do Denied := True; end;
      Check(Denied);
      R.Add('step',1,2,['SELECT 1'],['SELECT 1']);
      Denied := False;
      try R.Add('step',2,3,['SELECT 1'],['SELECT 1']);
      except on E: Exception do Denied := True; end;
      Check(Denied);
      Db.TransactionBegin(tbImmediate);
      try
        Denied := False;
        try
          M := TSqliteMigrationManager.Create(Db,R,'test');
          M.Free;
        except on E: Exception do Denied := True; end;
        Check(Denied,'Existing transaction rejected');
        Check(Db.TransactionActive,'Caller transaction not rolled back');
      finally Db.RollBack; end;
    finally R.Free; end;
  finally Db.Free; end;
end;


procedure TMigrationManagerTests.BaselineAtCurrent;
var A, B: TSqlDataBase; R: TSqliteMigrationRegistry; M: TSqliteMigrationManager;
    N: Int64; SchemaA, SchemaB: RawUtf8; Denied: Boolean; S: TMigrationStatus;
begin
  A := NewFixture;
  try
    B := NewFixture;
    try
      R := NewRegistry;
      try
        R.Add('add-score',1,2,['ALTER TABLE Item ADD COLUMN Score INTEGER NOT NULL DEFAULT 0',
          'UPDATE Item SET Score=7'],['SELECT count(*)=1 FROM Item WHERE Score=7']);
        M := TSqliteMigrationManager.Create(A,R,'test');
        try
          Denied := False;
          try M.Apply; except on E: Exception do Denied := True; end;
          Check(Denied,'Apply refuses absent baseline');
          Check(not A.TransactionActive);
          M.Baseline;
          M.Apply;
          Check(Pos('add-score',M.HistoryJson)>0);
        finally M.Free; end;
        // Direct bootstrap: caller validates schema and data; no claim
        // that historical migrations were actually executed.
        B.Execute('ALTER TABLE Item ADD COLUMN Score INTEGER NOT NULL DEFAULT 0');
        B.Execute('UPDATE Item SET Score=7');
        B.Execute('PRAGMA user_version=2');
        M := TSqliteMigrationManager.Create(B,R,'test');
        try
          M.Baseline;
          B.Execute('SELECT count(*) FROM SchemaMigration',N);
          CheckEqual(N,1);
          Check(Pos('baseline-fixture-2',M.HistoryJson)>0);
          Check(Pos('add-score',M.HistoryJson)=0);
          A.Execute('SELECT sql FROM sqlite_schema WHERE name=''Item''',SchemaA);
          B.Execute('SELECT sql FROM sqlite_schema WHERE name=''Item''',SchemaB);
          CheckEqual(SchemaA,SchemaB,'Equivalent schema');
          B.Execute('SELECT Score FROM Item WHERE ID=1',N);
          CheckEqual(N,7);
          B.Execute('UPDATE SchemaMigration SET DefinitionHash=''tampered''');
          Denied := False;
          try S := M.Inspect; except on E: Exception do Denied := True; end;
          Check(Denied,'Edited ledger rejected');
        finally M.Free; end;
      finally R.Free; end;
    finally B.Free; end;
  finally A.Free; end;
end;

end.
