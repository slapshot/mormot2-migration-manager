{ LAB-MIGRATION-01C: optimized, instrumented test binary, not a product executable. }
program MigrationBench;

{$mode delphi}{$H+}

uses
  cthreads, SysUtils, BaseUnix, mormot.core.base, mormot.core.os,
  mormot.db.raw.sqlite3, mormot.db.raw.sqlite3.static,
  mormot.ext.migration, mormot.ext.migration.sqlite;

const
  APP_ID = 1234567;
  FAMILY: RawUtf8 = 'migration-stress';
  MANIFEST: RawUtf8 = 'migration-stress-base-v1';
  DB_NAME = 'fixture.sqlite3';

type
  TSample = record
    Point: TMigrationTestPoint;
    StatementNumber: Integer;
    Stamp: Int64;
    InTransaction: Boolean;
  end;

var
  Samples: array[0..11999] of TSample;
  SampleCount: Integer;
  StartUs, EndUs: Int64;
  CrashMode: Boolean;
  ProbeDb: TSqlDataBase; // borrowed only while probe installed

procedure Require(Condition: Boolean; const Msg: string);
begin
  if not Condition then
    raise Exception.Create(Msg);
end;

function Num(N: Int64): RawUtf8;
begin
  Result := RawUtf8(IntToStr(N));
end;

function SpillCount(Db: TSqlDataBase): Integer;
var HighWater: Integer;
begin
  Result := 0;
  HighWater := 0;
  Require(sqlite3.db_status(Db.DB,SQLITE_DBSTATUS_CACHE_SPILL,
    @Result,@HighWater,0)=SQLITE_OK,'Cannot read cache spill counter');
end;

procedure Probe(Point: TMigrationTestPoint; StatementNumber: Integer;
  InTransaction: Boolean);
var S: string;
begin
  Require(SampleCount<Length(Samples),'Probe buffer exhausted');
  QueryPerformanceMicroSeconds(Samples[SampleCount].Stamp);
  Samples[SampleCount].Point := Point;
  Samples[SampleCount].StatementNumber := StatementNumber;
  Samples[SampleCount].InTransaction := InTransaction;
  Inc(SampleCount);
  if CrashMode and (Point=mtpAfterStatement) and (StatementNumber=2) then
  begin
    Require(InTransaction,'Missing transaction at spill probe');
    WriteLn('SPILL_READY=',SpillCount(ProbeDb));
    Flush(Output);
    ReadLn(S);
    raise Exception.Create('Spill probe released without SIGKILL');
  end;
end;

procedure DefineRegistry(R: TSqliteMigrationRegistry; const Workload: string;
  Rows, Steps: Integer);
var I: Integer; GateCheck: RawUtf8;
begin
  if Workload='bulk' then
    R.Add('bulk-v2',1,2,[
      'ALTER TABLE Item ADD COLUMN Score INTEGER NOT NULL DEFAULT 0',
      'UPDATE Item SET Score=ID*7,Payload=printf(''%0128d'',ID+1)',
      'CREATE UNIQUE INDEX IX_Item_Score ON Item(Score)'
    ],[
      'SELECT Allowed=1 AND (SELECT count(*) FROM Item WHERE Score=ID*7)='+
        Num(Rows)+' FROM TestGate WHERE ID=1'
    ])
  else
    for I := 1 to Steps do
    begin
      GateCheck := 'SELECT (SELECT Value FROM ChainState WHERE ID=1)='+Num(I);
      if I=2 then
        GateCheck := GateCheck+' AND (SELECT Allowed FROM TestGate WHERE ID=1)=1';
      R.Add('chain-'+Num(I),I,I+1,[
        'UPDATE ChainState SET Value=Value+1 WHERE ID=1'
      ],[GateCheck]);
    end;
end;

procedure Run;
var Db: TSqlDataBase; R: TSqliteMigrationRegistry; M: TSqliteMigrationManager;
    State: TMigrationStatus;
    Action, Journal, Workload, Root, Handshake: string;
    Rows, Steps, CachePages, I, SpillsBefore, SpillsAfter, Committed: Integer;
    V: RawUtf8;
    N: Int64;
    Heap: THeapStatus;
    Failed: Boolean;
begin
  fpUmask(&077);
  if (ParamCount=1) and (ParamStr(1)='--sqlite-version') then
  begin
    Db := TSqlDataBase.Create(':memory:');
    try
      Db.Execute('SELECT sqlite_version()',V);
      WriteLn(V);
    finally Db.Free; end;
    Exit;
  end;
  Require(ParamCount=6,'Expected action journal workload rows steps cache-pages');
  Action := ParamStr(1);
  Journal := ParamStr(2);
  Workload := ParamStr(3);
  Rows := StrToInt(ParamStr(4));
  Steps := StrToInt(ParamStr(5));
  CachePages := StrToInt(ParamStr(6));
  Require((Action='baseline') or (Action='apply') or (Action='replay') or
    (Action='fail') or (Action='crash') or (Action='race'),'Invalid action');
  Require((Journal='delete') or (Journal='wal'),'Invalid journal');
  Require((Workload='bulk') or (Workload='chain'),'Invalid workload');
  Require((Rows>=1) and (Rows<=5000000) and (Steps>=1) and (Steps<=500),
    'Fixture bounds');
  Require((Workload<>'bulk') or (Steps=1),'Bulk requires one step');
  Require((Action<>'crash') or (Workload='bulk'),'Crash requires bulk workload');
  Require((CachePages>=32) and (CachePages<=10000),'Cache bounds');
  Root := GetEnvironmentVariable('MM_MIGRATION_LAB_ROOT');
  Require((Root<>'') and (ExpandFileName(Root)=GetCurrentDir) and
    (Pos('lab-migration-01-',ExtractFileName(Root))=1) and
    FileExists('lab.owner') and FileExists(DB_NAME),'Private fixture required');
  // DBOpen on POSIX selects unix-excl by default, BEFORE PRAGMA locking_mode.
  // For the multiprocess race only, the URI vfs option overrides that choice.
  // No CREATE flag: never silently create an alternate empty fixture.
  if Action='race' then
    Db := TSqlDataBase.Create('file:fixture.sqlite3?mode=rw&vfs=unix','',
      SQLITE_OPEN_READWRITE or SQLITE_OPEN_URI)
  else
    Db := TSqlDataBase.Create(DB_NAME);
  try
    Db.UseCache := False;
    Db.BusyTimeout := 30000;
    Db.Execute('PRAGMA locking_mode=NORMAL',V);
    Require(SameText(string(V),'normal'),'Wrong locking mode');
    Db.Execute('PRAGMA journal_mode',V);
    Require(SameText(string(V),Journal),'Wrong journal');
    Db.Execute('PRAGMA synchronous=FULL');
    Db.Execute('PRAGMA foreign_keys=ON');
    Db.Execute('PRAGMA cache_size='+Num(CachePages));
    Db.Execute('PRAGMA cache_spill=ON');
    Db.Execute('PRAGMA wal_autocheckpoint=1000');
    Db.Execute('PRAGMA cache_size',N);
    Require(N=CachePages,'Wrong cache size');
    Db.Execute('PRAGMA cache_spill',N);
    Require(N>0,'Spill disabled');
    Db.Execute('PRAGMA synchronous',N);
    Require(N=2,'Wrong synchronous');
    Db.Execute('PRAGMA foreign_keys',N);
    Require(N=1,'Foreign keys disabled');
    Db.Execute('SELECT sqlite_version()',V);
    WriteLn('SQLITE_VERSION=',V);
    Db.Execute('SELECT sqlite_source_id()',V);
    WriteLn('SQLITE_SOURCE_ID=',V);
    Db.Execute('PRAGMA page_size',N);
    WriteLn('PAGE_SIZE=',N);
    WriteLn('CACHE_PAGES=',CachePages);
    if Action='race' then
      WriteLn('REQUESTED_VFS=unix');
    R := TSqliteMigrationRegistry.Create(FAMILY,APP_ID,1,MANIFEST);
    try
      DefineRegistry(R,Workload,Rows,Steps);
      M := TSqliteMigrationManager.Create(Db,R,'migration-stress');
      try
        if Action='baseline' then
        begin
          M.Baseline;
          State := M.Inspect;
          Require(State.HasHistory and (State.CurrentVersion=1) and
            (State.Pending=Steps),'Wrong baseline');
        end
        else
        begin
          if Action='race' then
          begin
            WriteLn('RACE_READY');
            Flush(Output);
            ReadLn(Handshake);
            Require(Handshake='go','Invalid race release');
          end;
          SampleCount := 0;
          CrashMode := Action='crash';
          ProbeDb := Db;
          SpillsBefore := SpillCount(Db);
          Failed := False;
          M.SetMigrationTestProbe(Probe);
          try
            QueryPerformanceMicroSeconds(StartUs);
            try
              M.Apply;
            except
              on E: Exception do
                if (Action='fail') and (E.Message='Migration postcondition failed') then
                  Failed := True
                else
                  raise;
            end;
            QueryPerformanceMicroSeconds(EndUs);
          finally
            M.SetMigrationTestProbe(nil);
            ProbeDb := nil;
          end;
          Require(not CrashMode,'Crash marker not reached');
          Require(Failed=(Action='fail'),'Unexpected outcome');
          Require(not Db.TransactionActive,'Transaction still active');
          SpillsAfter := SpillCount(Db);
          State := M.Inspect;
          Require(State.HasHistory,'Missing history');
          if Failed then
          begin
            if Workload='bulk' then
              Require(State.CurrentVersion=1,'Bulk rollback version')
            else
              Require(State.CurrentVersion=2,'Chain partial commit version');
          end
          else
            Require((State.CurrentVersion=Steps+1) and (State.Pending=0),
              'Wrong target version');
          Committed := 0;
          for I := 0 to SampleCount-1 do
          begin
            if Samples[I].Point=mtpAfterCommit then Inc(Committed);
            WriteLn('POINT=',Ord(Samples[I].Point),',',Samples[I].StatementNumber,
              ',',Samples[I].Stamp-StartUs,',',Ord(Samples[I].InTransaction));
          end;
          WriteLn('APPLY_US=',EndUs-StartUs);
          WriteLn('COMMITTED_STEPS=',Committed);
          WriteLn('SPILLS=',SpillsAfter-SpillsBefore);
          Heap := GetHeapStatus;
          WriteLn('PASCAL_HEAP_ALLOCATED=',Heap.TotalAllocated);
          WriteLn('FINAL_VERSION=',State.CurrentVersion);
          WriteLn('EXPECTED_FAILURE=',Ord(Failed));
        end;
      finally M.Free; end;
    finally R.Free; end;
  finally Db.Free; end;
  WriteLn('BENCH_PASS=',Action);
end;

begin
  try
    Run;
  except
    on E: Exception do
    begin
      WriteLn('BENCH_FAIL=',E.ClassName,': ',E.Message);
      ExitCode := 1;
    end;
  end;
end.
