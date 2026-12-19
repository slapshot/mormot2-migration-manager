{ Additional negative contracts for the standalone candidate. }
unit mmigration.tests.contracts;

{$mode delphi}{$H+}

interface

uses mormot.core.test;

type
  TMigrationContractTests = class(TSynTestCase)
  private
    procedure RejectStep(const Statement, ExpectedError: RawByteString;
      ExpectSqliteError: Boolean);
  published
    procedure SqlFailure;
    procedure UniqueFailure;
    procedure DeferredForeignKeyFailure;
    procedure RejectConnectionPolicy;
    procedure RejectSealedRegistry;
    procedure RejectLedgerGapAndObjects;
    procedure BackendBoundary;
    procedure InstanceFaultIsolation;
  end;

implementation

uses SysUtils, mormot.core.base, mormot.db.raw.sqlite3, mormot.ext.migration, mormot.ext.migration.sqlite;

function NewFixture: TSqlDataBase;
begin
  Result := TSqlDataBase.Create(':memory:');
  try
    Result.UseCache := False;
    Result.Execute('PRAGMA foreign_keys=ON');
    Result.Execute('PRAGMA synchronous=FULL');
    Result.Execute('PRAGMA application_id=1234567');
    Result.Execute('PRAGMA user_version=1');
    Result.Execute('CREATE TABLE Item(ID INTEGER PRIMARY KEY,Name TEXT NOT NULL UNIQUE)');
    Result.Execute('INSERT INTO Item VALUES(1,''one''),(2,''two'')');
    Result.Execute('CREATE TABLE Child(ID INTEGER PRIMARY KEY,ItemID INTEGER NOT NULL '+
      'REFERENCES Item(ID) DEFERRABLE INITIALLY DEFERRED)');
  except
    Result.Free;
    raise;
  end;
end;

function NewRegistry: TSqliteMigrationRegistry;
begin
  Result := TSqliteMigrationRegistry.Create('contract-fixture',1234567,1,
    'contract-fixture-v1');
end;

procedure TMigrationContractTests.RejectStep(const Statement, ExpectedError: RawByteString;
  ExpectSqliteError: Boolean);
var Db: TSqlDataBase; R: TSqliteMigrationRegistry; M: TSqliteMigrationManager;
    N: Int64; Denied: Boolean; Before: RawUtf8; S: TMigrationStatus;
begin
  Db := NewFixture;
  try
    R := NewRegistry;
    try
      R.Add('failure',1,2,[
        'ALTER TABLE Item ADD COLUMN Score INTEGER',
        'UPDATE Item SET Name=''changed'' WHERE ID=1',
        RawUtf8(Statement)
      ],['SELECT 1']);
      M := TSqliteMigrationManager.Create(Db,R,'contract-test');
      try
        M.Baseline;
        Before := M.HistoryJson;
        Denied := False;
        try
          M.Apply;
        except
          on E: Exception do
          begin
            Denied := True;
            if ExpectSqliteError then
              Check(E is ESqlite3Exception,'Expected native SQL failure')
            else
              CheckEqual(E.Message,string(ExpectedError));
          end;
        end;
        Check(Denied,'Failure rejected');
        Check(not Db.TransactionActive);
        S := M.Inspect;
        CheckEqual(S.CurrentVersion,1);
        Check(M.HistoryJson=Before,'Ledger unchanged');
        Db.Execute('SELECT count(*) FROM pragma_table_info(''Item'') WHERE name=''Score''',N);
        CheckEqual(N,0,'DDL rollback');
        Db.Execute('SELECT count(*) FROM Item WHERE (ID=1 AND Name=''one'') OR (ID=2 AND Name=''two'')',N);
        CheckEqual(N,2,'DML rollback');
        Db.Execute('SELECT count(*) FROM Child',N);
        CheckEqual(N,0,'Child unchanged');
        Db.Execute('SELECT count(*) FROM pragma_foreign_key_check',N);
        CheckEqual(N,0,'No FK violations after rollback');
      finally M.Free; end;
    finally R.Free; end;
  finally Db.Free; end;
end;

procedure TMigrationContractTests.SqlFailure;
begin
  RejectStep('INSERT INTO MissingTable VALUES(1)','',True);
end;

procedure TMigrationContractTests.UniqueFailure;
begin
  RejectStep('UPDATE Item SET Name=''duplicate''','',True);
end;

procedure TMigrationContractTests.DeferredForeignKeyFailure;
begin
  RejectStep('INSERT INTO Child VALUES(1,999)','Migration foreign key check failed',False);
end;

procedure TMigrationContractTests.RejectConnectionPolicy;
var Db: TSqlDataBase; R: TSqliteMigrationRegistry; M: TSqliteMigrationManager;
    Denied: Boolean; N: Int64; S: TMigrationStatus;
begin
  Db := NewFixture;
  try
    R := NewRegistry;
    try
      R.Add('change',1,2,['UPDATE Item SET Name=''changed'' WHERE ID=1'],['SELECT 1']);
      M := TSqliteMigrationManager.Create(Db,R,'contract-test');
      try
        M.Baseline;
        Db.Execute('PRAGMA foreign_keys=OFF');
        Denied := False;
        try M.Apply; except on E: Exception do
          begin
            Denied := True;
            CheckEqual(E.Message,'Migration requires foreign keys');
          end;
        end;
        Check(Denied);
        Check(not Db.TransactionActive);
        Db.Execute('PRAGMA foreign_keys=ON');
        Db.Execute('PRAGMA synchronous=NORMAL');
        Denied := False;
        try M.Apply; except on E: Exception do
          begin
            Denied := True;
            CheckEqual(E.Message,'Migration requires synchronous FULL');
          end;
        end;
        Check(Denied);
        Check(not Db.TransactionActive);
        Db.Execute('PRAGMA synchronous=FULL');
        S := M.Inspect;
        CheckEqual(S.CurrentVersion,1);
        Db.Execute('SELECT count(*) FROM Item WHERE ID=1 AND Name=''one''',N);
        CheckEqual(N,1);
        M.Apply;
        S := M.Inspect;
        CheckEqual(S.CurrentVersion,2);
      finally M.Free; end;
    finally R.Free; end;
  finally Db.Free; end;
end;

procedure TMigrationContractTests.RejectSealedRegistry;
var Db: TSqlDataBase; R: TSqliteMigrationRegistry; M: TSqliteMigrationManager;
    Denied: Boolean;
begin
  Db := NewFixture;
  try
    R := NewRegistry;
    try
      R.Add('first',1,2,['SELECT 1'],['SELECT 1']);
      M := TSqliteMigrationManager.Create(Db,R,'contract-test');
      try
        Denied := False;
        try R.Add('second',2,3,['SELECT 1'],['SELECT 1']);
        except on E: Exception do
          begin
            Denied := True;
            CheckEqual(E.Message,'Migration registry sealed');
          end;
        end;
        Check(Denied);
        CheckEqual(R.TargetVersion,2);
      finally M.Free; end;
    finally R.Free; end;
  finally Db.Free; end;
end;

procedure TMigrationContractTests.RejectLedgerGapAndObjects;
var Db: TSqlDataBase; R: TSqliteMigrationRegistry; M: TSqliteMigrationManager;
    S: TMigrationStatus; Denied: Boolean;
begin
  Db := NewFixture;
  try
    R := NewRegistry;
    try
      R.Add('first',1,2,['SELECT 1'],['SELECT 1']);
      R.Add('second',2,3,['SELECT 1'],['SELECT 1']);
      M := TSqliteMigrationManager.Create(Db,R,'contract-test');
      try
        M.Baseline;
        M.Apply;
        Db.Execute('CREATE INDEX IX_Unexpected ON SchemaMigration(BuildId)');
        Denied := False;
        try S := M.Inspect; except on E: Exception do Denied := True; end;
        Check(Denied,'Extra ledger object rejected');
        Db.Execute('DROP INDEX IX_Unexpected');
        S := M.Inspect;
        CheckEqual(S.CurrentVersion,3);
        Db.Execute('DELETE FROM SchemaMigration WHERE ToVersion=2');
        Denied := False;
        try S := M.Inspect; except on E: Exception do Denied := True; end;
        Check(Denied,'Ledger gap rejected');
      finally M.Free; end;
    finally R.Free; end;
  finally Db.Free; end;
end;

procedure TMigrationContractTests.BackendBoundary;
var Db: TSqlDataBase; R, Wrong: TMigrationRegistry;
    B: TSqliteMigrationBackend; M: TDatabaseMigrationManager;
    S: TMigrationStatus; Denied: Boolean;
begin
  Db := NewFixture;
  try
    B := TSqliteMigrationBackend.Create(Db);
    try
      Wrong := TMigrationRegistry.Create('contract-fixture',1234567,1,
        'contract-fixture-v1','another-ledger-format');
      try
        Denied := False;
        try
          M := TDatabaseMigrationManager.Create(B,Wrong,'contract-test');
          M.Free;
        except
          on E: Exception do
          begin
            Denied := True;
            CheckEqual(E.Message,'Migration ledger identity mismatch');
          end;
        end;
        Check(Denied,'Mismatched ledger identity rejected');
        Wrong.Add('first',1,2,['SELECT 1'],['SELECT 1']);
        CheckEqual(Wrong.TargetVersion,2,'Failed construction did not seal registry');
        Check(not B.TransactionActive);
        Check(not B.HasHistory);
      finally Wrong.Free; end;
      R := TMigrationRegistry.Create('contract-fixture',1234567,1,
        'contract-fixture-v1',B.LedgerIdentity);
      try
        R.Add('first',1,2,['SELECT 1'],['SELECT 1']);
        M := TDatabaseMigrationManager.Create(B,R,'contract-test');
        try
          M.Baseline;
          M.Apply;
          S := M.Inspect;
          CheckEqual(S.CurrentVersion,2);
          Check(S.HasHistory);
        finally M.Free; end;
        CheckEqual(B.CurrentVersion,2,'Core manager borrows adapter');
      finally R.Free; end;
    finally B.Free; end;
    Check(not Db.TransactionActive,'Adapter borrows database');
  finally Db.Free; end;
end;

procedure TMigrationContractTests.InstanceFaultIsolation;
var A, B: TSqlDataBase; R: TSqliteMigrationRegistry;
    MA, MB: TSqliteMigrationManager; S: TMigrationStatus;
    Denied: Boolean;
begin
  A := NewFixture;
  try
    B := NewFixture;
    try
      R := NewRegistry;
      try
        R.Add('first',1,2,['UPDATE Item SET Name=''changed'' WHERE ID=1'],['SELECT 1']);
        MA := TSqliteMigrationManager.Create(A,R,'contract-test');
        try
          MB := TSqliteMigrationManager.Create(B,R,'contract-test');
          try
            MA.Baseline;
            MB.Baseline;
            MA.SetMigrationCommitTestFailure(True);
            MB.Apply;
            S := MB.Inspect;
            CheckEqual(S.CurrentVersion,2,'Fault is not shared with another manager');
            Denied := False;
            try MA.Apply; except
              on E: Exception do
              begin
                Denied := True;
                CheckEqual(E.Message,'Injected migration commit failure');
              end;
            end;
            Check(Denied);
            Check(not A.TransactionActive);
            S := MA.Inspect;
            CheckEqual(S.CurrentVersion,1);
            MA.SetMigrationCommitTestFailure(False);
            MA.Apply;
            S := MA.Inspect;
            CheckEqual(S.CurrentVersion,2);
          finally MB.Free; end;
        finally MA.Free; end;
      finally R.Free; end;
    finally B.Free; end;
  finally A.Free; end;
end;

end.
