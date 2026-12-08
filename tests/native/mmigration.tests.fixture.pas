{ Multiprocess fixture for atomicity and crash tests; test runner only. }
unit mmigration.tests.fixture;

{$mode delphi}{$H+}

interface

function RunMigrationManagerLab(const Action, Journal: string): Integer;

implementation

uses SysUtils, BaseUnix, mormot.core.base, mormot.db.raw.sqlite3,
  mormot.ext.migration, mormot.ext.migration.sqlite;

const
  DB_NAME = 'fixture.sqlite3';
  APP_ID = 1234567;
  FAMILY: RawUtf8 = 'migration-lab';
  STEP_ID: RawUtf8 = 'add-score';
  SQL_DDL: RawUtf8 = 'ALTER TABLE Item ADD COLUMN Score INTEGER NOT NULL DEFAULT 0';
  SQL_DML: RawUtf8 = 'UPDATE Item SET Name=''changed'',Score=ID*7';
  SQL_CHECK: RawUtf8 = 'SELECT Allowed FROM TestGate WHERE ID=1';

procedure Require(Condition: Boolean; const Msg: string);
begin
  if not Condition then
    raise Exception.Create(Msg);
end;

// The child cannot proceed autonomously after the marker. The parent kills it
// with stdin open; EOF or newline is an error, not permission to continue.
var CrashPhase: string;

function IsCrashPhase(const Phase: string): Boolean;
begin
  Result := (Phase='before-ddl') or (Phase='after-ddl') or
    (Phase='after-dml') or (Phase='after-validation') or
    (Phase='after-ledger') or (Phase='after-version') or
    (Phase='before-commit') or (Phase='after-commit');
end;

procedure CrashProbe(Point: TMigrationTestPoint; StatementNumber: Integer;
  InTransaction: Boolean);
var Phase, UnexpectedRelease: string;
begin
  Phase := '';
  case Point of
    mtpBeforeStatements: Phase := 'before-ddl';
    mtpAfterStatement:
      case StatementNumber of
        1: Phase := 'after-ddl';
        2: Phase := 'after-dml';
      end;
    mtpAfterValidation: Phase := 'after-validation';
    mtpAfterLedger: Phase := 'after-ledger';
    mtpAfterVersion: Phase := 'after-version';
    mtpBeforeCommit: Phase := 'before-commit';
    mtpAfterCommit: Phase := 'after-commit';
  end;
  if (Phase='') or (Phase<>CrashPhase) then Exit;
  Require(InTransaction=(Point<>mtpAfterCommit),'Unexpected transaction state at probe');
  WriteLn('CRASH_READY=',Phase,':',Ord(InTransaction));
  Flush(Output);
  ReadLn(UnexpectedRelease);
  raise Exception.Create('Crash probe released without SIGKILL');
end;

function RunMigrationManagerLab(const Action, Journal: string): Integer;
var
  Db: TSqlDataBase;
  R: TSqliteMigrationRegistry;
  M: TSqliteMigrationManager;
  S: TMigrationStatus;
  Root: string;
  Value: RawUtf8;
  N: Int64;
  Rejected: Boolean;
begin
  Result := 1;
  try
    fpUmask(&077);
    Root := GetEnvironmentVariable('MM_MIGRATION_LAB_ROOT');
    Require((Root<>'') and (ExpandFileName(Root)=GetCurrentDir) and
      (Pos('lab-migration-01-',ExtractFileName(Root))=1) and
      FileExists('lab.owner'),'Private lab fixture required');
    Require((Journal='delete') or (Journal='wal'),'Unknown journal profile');
    Require((Action='init') or (Action='fail') or (Action='apply') or
      (Action='replay') or (Action='crash'),'Unknown lab action');
    if Action='crash' then
    begin
      CrashPhase := GetEnvironmentVariable('MM_MIGRATION_LAB_PHASE');
      Require(IsCrashPhase(CrashPhase),'Unknown crash phase');
    end;
    Require(FileExists(DB_NAME)=(Action<>'init'),'Unexpected fixture presence');
    Db := TSqlDataBase.Create(DB_NAME);
    try
      Db.UseCache := False;
      if Action='init' then
        Db.Execute('PRAGMA journal_mode='+RawUtf8(Journal),Value)
      else
        Db.Execute('PRAGMA journal_mode',Value);
      Require(SameText(string(Value),Journal),'Unexpected journal mode');
      Db.Execute('PRAGMA synchronous=FULL');
      Db.Execute('PRAGMA foreign_keys=ON');
      Db.Execute('PRAGMA synchronous',N);
      Require(N=2,'Unexpected synchronous');
      Db.Execute('PRAGMA foreign_keys',N);
      Require(N=1,'Unexpected foreign_keys');
      Db.Execute('SELECT sqlite_version()',Value);
      WriteLn('SQLITE_VERSION=',Value);
      Db.Execute('SELECT sqlite_source_id()',Value);
      WriteLn('SQLITE_SOURCE_ID=',Value);
      WriteLn('JOURNAL=',Journal);
      if Action='init' then
      begin
        Db.Execute('PRAGMA application_id=1234567');
        Db.Execute('PRAGMA user_version=1');
        Db.Execute('CREATE TABLE Item(ID INTEGER PRIMARY KEY,Name TEXT NOT NULL)');
        Db.Execute('INSERT INTO Item VALUES(1,''one''),(2,''two''),(3,''three'')');
        Db.Execute('CREATE TABLE Child(ID INTEGER PRIMARY KEY,ItemID INTEGER NOT NULL REFERENCES Item(ID))');
        Db.Execute('INSERT INTO Child VALUES(1,2)');
        Db.Execute('CREATE TABLE TestGate(ID INTEGER PRIMARY KEY,Allowed INTEGER NOT NULL CHECK(Allowed IN (0,1)))');
        Db.Execute('INSERT INTO TestGate VALUES(1,0)');
      end;
      R := TSqliteMigrationRegistry.Create(FAMILY,APP_ID,1,'migration-lab-base-v1');
      try
        R.Add(STEP_ID,1,2,[SQL_DDL,SQL_DML],[SQL_CHECK]);
        M := TSqliteMigrationManager.Create(Db,R,'migration-lab');
        try
          if Action='init' then
          begin
            M.Baseline;
            S := M.Inspect;
            Require(S.HasHistory and (S.CurrentVersion=1) and (S.Pending=1),
              'Invalid baseline');
          end
          else
          begin
            S := M.Inspect;
            if Action='replay' then
              Require(S.HasHistory and (S.CurrentVersion=2) and (S.Pending=0),
                'Unexpected replay version')
            else
              Require(S.HasHistory and (S.CurrentVersion=1) and (S.Pending=1),
                'Unexpected starting version');
            WriteLn('PLAN=',M.StatusJson);
            Rejected := False;
            if Action='crash' then
            begin
              M.SetMigrationTestProbe(CrashProbe);
              try
                M.Apply;
                raise Exception.Create('Crash probe not reached');
              finally
                M.SetMigrationTestProbe(nil);
                CrashPhase := '';
              end;
            end;
            try
              M.Apply;
            except
              on E: Exception do
                if (Action='fail') and (E.Message='Migration postcondition failed') then
                begin
                  Rejected := True;
                  WriteLn('EXPECTED_FAILURE=',E.Message);
                end
                else
                  raise;
            end;
            Require(Rejected=(Action='fail'),'Unexpected migration outcome');
            Require(not Db.TransactionActive,'Transaction still active');
            S := M.Inspect;
            if Action='fail' then
              Require(S.HasHistory and (S.CurrentVersion=1) and (S.Pending=1),
                'Invalid rollback state')
            else
              Require(S.HasHistory and (S.CurrentVersion=2) and (S.Pending=0),
                'Invalid committed state');
          end;
        finally
          M.Free;
        end;
      finally
        R.Free;
      end;
    finally
      Db.Free;
    end;
    WriteLn('LAB_ACTION_PASS=',Action);
    Result := 0;
  except
    on E: Exception do
      WriteLn('LAB_ACTION_FAIL=',E.ClassName,': ',E.Message);
  end;
end;

end.
