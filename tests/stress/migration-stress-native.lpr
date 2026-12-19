program MigrationStressNative;

{$mode delphi}{$H+}{$B-}

uses
  cthreads, SysUtils, Classes, BaseUnix, Unix, fpjson, jsonparser,
  mormot.core.base, mormot.core.os, mormot.core.test, mormot.crypt.core,
  mmigration.stress.oracle;

const
  // Enum ordinals match TMigrationTestPoint in mormot.ext.migration.pas
  PT_BEFORE_SQL = 0;
  PT_AFTER_SQL = 1;
  PT_AFTER_VALIDATION = 2;
  PT_AFTER_LEDGER = 3;
  PT_AFTER_VERSION = 4;
  PT_BEFORE_COMMIT = 5;
  PT_AFTER_COMMIT = 6;
  PT_BEFORE_BEGIN = 7;
  PT_AFTER_BEGIN = 8;
  PT_AFTER_INSPECT = 9;
  PT_AFTER_CHECKS = 10;
  PT_IDLE_COMMIT = 11;

type
  TPointEvent = record
    Kind, StmtNo, InTx: Integer;
    StampUs: Int64;
  end;

  TStressTestBase = class(TSynTestCase)
  protected
    FBinary, FStaging, FSelf, FProfile, FVersion, FSourceId: string;
    procedure InitEnv;
    procedure Must(Condition: Boolean; const Msg: string);
    function MakeFixtureDir(const ParentDir: string): string;
    procedure CleanupFixtureDir(const Dir: string);
    function PhysicalSizes(const DbPath: string): TJSONObject;
    function VerifyDb(const DbPath, EvidenceDir, LabelText, Journal, Workload: string;
      Rows, Steps, Version, Allowed: Integer; out OracleUs: Int64): TJSONObject;
    function ParseBenchLog(const LogText, Action, Workload: string;
      ExpectedCache: Integer): TJSONObject;
    function RunBench(const RootDir, EvidenceDir, Action, Journal, Workload: string;
      Rows, Steps, CachePages: Integer): TJSONObject;
    procedure CheckUnchangedSchema(BeforeState, AfterState: TJSONObject; const Workload: string);
    function RunWorkloadCase(const Journal, Workload: string; Rows, Steps, RoundNo: Integer;
      FailureCase: Boolean): TJSONObject;
    function RunSpillCase(const Journal: string; Rows: Integer): TJSONObject;
    function RunRaceCase(const Journal: string; Rows, Workers: Integer;
      Shared: Boolean): TJSONObject;
  end;

  TStressWorkloadsTests = class(TStressTestBase)
  published
    procedure WorkloadsAndFailureRetry;
  end;

  TStressSpillCrashTests = class(TStressTestBase)
  published
    procedure SpillCrashDelete;
    procedure SpillCrashWal;
  end;

  TStressConcurrencyTests = class(TStressTestBase)
  published
    procedure RaceDelete;
    procedure RaceWal;
  end;

  TStressWorkloadsSuite = class(TSynTestsLogged)
  published
    procedure Workloads;
  end;

  TStressSpillSuite = class(TSynTestsLogged)
  published
    procedure SpillCrash;
  end;

  TStressRaceSuite = class(TSynTestsLogged)
  published
    procedure ConcurrencyRace;
  end;

  TStressAllSuite = class(TSynTestsLogged)
  published
    procedure Workloads;
    procedure SpillCrash;
    procedure ConcurrencyRace;
  end;

procedure Require(Condition: Boolean; const Msg: string);
begin
  if not Condition then
    raise Exception.Create(Msg);
end;

procedure SaveText(const Name: string; const Content: RawByteString);
var S: TFileStream;
begin
  S := TFileStream.Create(Name, fmCreate);
  try
    if Content <> '' then
      S.WriteBuffer(Content[1], Length(Content));
  finally
    S.Free;
  end;
end;

function ReadText(const Name: string): RawByteString;
var S: TFileStream;
begin
  S := TFileStream.Create(Name, fmOpenRead or fmShareDenyWrite);
  try
    Require(S.Size <= 64 * 1024 * 1024, 'File too large: ' + Name);
    SetLength(Result, S.Size);
    if Result <> '' then
      S.ReadBuffer(Result[1], Length(Result));
  finally
    S.Free;
  end;
end;

procedure EnsureDir700(const Path: string);
var Parent: string;
begin
  if DirectoryExists(Path) then Exit;
  Parent := ExtractFileDir(ExcludeTrailingPathDelimiter(Path));
  if (Parent <> '') and (Parent <> Path) and not DirectoryExists(Parent) then
    EnsureDir700(Parent);
  Require(fpMkdir(PChar(Path), &700) = 0, 'Cannot create directory: ' + Path);
end;

function Field(O: TJSONObject; const Name: string): TJSONData;
begin
  Result := O.Find(Name);
  Require(Result <> nil, 'Missing JSON field: ' + Name);
end;

function AsArray(D: TJSONData): TJSONArray;
begin
  Require(D.JSONType = jtArray, 'Expected JSON array');
  Result := TJSONArray(D);
end;

function AsObject(D: TJSONData): TJSONObject;
begin
  Require(D.JSONType = jtObject, 'Expected JSON object');
  Result := TJSONObject(D);
end;

function ParseObject(const Text: RawByteString): TJSONObject;
var D: TJSONData;
begin
  D := GetJSON(string(Text));
  try
    Result := AsObject(D);
  except
    D.Free;
    raise;
  end;
end;

function JsonEqual(A, B: TJSONData): Boolean;
var I: Integer; Other: TJSONData;
begin
  if (A = nil) or (B = nil) then Exit(A = B);
  if A.JSONType <> B.JSONType then Exit(False);
  case A.JSONType of
    jtObject:
      begin
        if A.Count <> B.Count then Exit(False);
        for I := 0 to A.Count - 1 do
        begin
          Other := TJSONObject(B).Find(TJSONObject(A).Names[I]);
          if (Other = nil) or not JsonEqual(A.Items[I], Other) then Exit(False);
        end;
        Result := True;
      end;
    jtArray:
      begin
        if A.Count <> B.Count then Exit(False);
        for I := 0 to A.Count - 1 do
          if not JsonEqual(A.Items[I], B.Items[I]) then Exit(False);
        Result := True;
      end;
  else
    Result := A.AsJSON = B.AsJSON;
  end;
end;

function MedianDouble(const Values: array of Double): Double;
var
  Sorted: array of Double;
  I, J, N: Integer;
  Tmp: Double;
begin
  N := Length(Values);
  Require(N > 0, 'Empty median array');
  SetLength(Sorted, N);
  for I := 0 to N - 1 do Sorted[I] := Values[I];
  for I := 0 to N - 2 do
    for J := I + 1 to N - 1 do
      if Sorted[J] < Sorted[I] then
      begin
        Tmp := Sorted[I]; Sorted[I] := Sorted[J]; Sorted[J] := Tmp;
      end;
  if (N and 1) = 1 then
    Result := Sorted[N div 2]
  else
    Result := (Sorted[(N div 2) - 1] + Sorted[N div 2]) / 2.0;
end;

function FreeBytesOnFs(const Path: string): Int64;
var
  FS: TStatFS;
begin
  Require(fpStatFS(PChar(Path), @FS) = 0, 'statfs failed on ' + Path);
  Result := Int64(FS.bavail) * Int64(FS.bsize);
end;

procedure CollectNativeLogs(const Dir: string; List: TStrings);
var
  SR: TSearchRec;
  Full: string;
begin
  if not DirectoryExists(Dir) then Exit;
  if FindFirst(IncludeTrailingPathDelimiter(Dir) + '*', faAnyFile, SR) = 0 then
  try
    repeat
      if (SR.Name = '.') or (SR.Name = '..') then Continue;
      Full := IncludeTrailingPathDelimiter(Dir) + SR.Name;
      if (SR.Attr and faDirectory) <> 0 then
        CollectNativeLogs(Full, List)
      else if (Copy(SR.Name, Length(SR.Name) - 3, 4) = '.log') and
              (Pos('.oracle.log', SR.Name) = 0) and
              (Pos('.heap.log', SR.Name) = 0) and
              (Pos('.resource.log', SR.Name) = 0) and
              (Pos('.stderr.log', SR.Name) = 0) then
        List.Add(Full);
    until FindNext(SR) <> 0;
  finally
    FindClose(SR);
  end;
end;

procedure VerifyAllRuntimeLogs(const StagingDir, ExpectedSourceId: string);
var
  Logs, Lines: TStringList;
  I, J, Found: Integer;
  Obj: TJSONObject;
begin
  Logs := TStringList.Create;
  try
    CollectNativeLogs(StagingDir, Logs);
    Logs.Sort;
    for I := 0 to Logs.Count - 1 do
    begin
      Lines := TStringList.Create;
      try
        Lines.Text := string(ReadText(Logs[I]));
        Found := 0;
        for J := 0 to Lines.Count - 1 do
          if Pos('SQLITE_SOURCE_ID=', Lines[J]) = 1 then
          begin
            Require(Lines[J] = 'SQLITE_SOURCE_ID=' + ExpectedSourceId,
              'Native SQLite source mismatch in ' + Logs[I]);
            Inc(Found);
          end;
        Require(Found = 1, 'Missing/duplicate SQLITE_SOURCE_ID in ' + Logs[I]);
      finally
        Lines.Free;
      end;
    end;
    Obj := TJSONObject.Create;
    try
      Obj.Add('source_id', ExpectedSourceId);
      Obj.Add('native_logs_checked', Logs.Count);
      SaveText(StagingDir + '/runtime-verification.json', RawByteString(Obj.FormatJSON + #10));
    finally
      Obj.Free;
    end;
  finally
    Logs.Free;
  end;
end;

function BuildBenchmarkSummary(Results: TJSONArray): TJSONArray;
type
  TGroupKey = record
    Journal, Workload: string;
    Rows, Steps: Integer;
  end;
var
  Keys: array of TGroupKey;
  I, J, K, GIdx, N: Integer;
  Item, ApplyObj, PhaseObj, Entry, MedPhases: TJSONObject;
  Found: Boolean;
  ApplyVals, RssVals, CpuVals, PhaseVals: array of Double;
  MinVal, MaxVal, MedVal, Thpt: Double;
  PhaseName: string;
  GroupItems: array of TJSONObject;
begin
  Result := TJSONArray.Create;
  SetLength(Keys, 0);
  try
    for I := 0 to Results.Count - 1 do
    begin
      Item := AsObject(Results.Items[I]);
      if Field(Item, 'failure_case').AsBoolean then Continue;
      Found := False;
      for J := 0 to High(Keys) do
        if (Keys[J].Journal = Field(Item, 'journal').AsString) and
           (Keys[J].Workload = Field(Item, 'workload').AsString) and
           (Keys[J].Rows = Field(Item, 'rows').AsInteger) and
           (Keys[J].Steps = Field(Item, 'steps').AsInteger) then
        begin
          Found := True; Break;
        end;
      if not Found then
      begin
        GIdx := Length(Keys);
        SetLength(Keys, GIdx + 1);
        Keys[GIdx].Journal := Field(Item, 'journal').AsString;
        Keys[GIdx].Workload := Field(Item, 'workload').AsString;
        Keys[GIdx].Rows := Field(Item, 'rows').AsInteger;
        Keys[GIdx].Steps := Field(Item, 'steps').AsInteger;
      end;
    end;

    for GIdx := 0 to High(Keys) do
    begin
      SetLength(GroupItems, 0);
      for I := 0 to Results.Count - 1 do
      begin
        Item := AsObject(Results.Items[I]);
        if Field(Item, 'failure_case').AsBoolean then Continue;
        if (Field(Item, 'journal').AsString = Keys[GIdx].Journal) and
           (Field(Item, 'workload').AsString = Keys[GIdx].Workload) and
           (Field(Item, 'rows').AsInteger = Keys[GIdx].Rows) and
           (Field(Item, 'steps').AsInteger = Keys[GIdx].Steps) then
        begin
          N := Length(GroupItems);
          SetLength(GroupItems, N + 1);
          GroupItems[N] := Item;
        end;
      end;
      N := Length(GroupItems);
      SetLength(ApplyVals, N);
      SetLength(RssVals, N);
      SetLength(CpuVals, N);
      MinVal := 1e30; MaxVal := -1.0;
      for I := 0 to N - 1 do
      begin
        ApplyObj := AsObject(Field(GroupItems[I], 'apply'));
        ApplyVals[I] := Field(ApplyObj, 'apply_us').AsFloat;
        if ApplyVals[I] < MinVal then MinVal := ApplyVals[I];
        if ApplyVals[I] > MaxVal then MaxVal := ApplyVals[I];
        RssVals[I] := Field(ApplyObj, 'peak_rss_kib').AsFloat;
        CpuVals[I] := Field(ApplyObj, 'cpu_user_s').AsFloat + Field(ApplyObj, 'cpu_system_s').AsFloat;
      end;
      MedVal := MedianDouble(ApplyVals);

      Entry := TJSONObject.Create;
      Result.Add(Entry);
      Entry.Add('journal', Keys[GIdx].Journal);
      Entry.Add('workload', Keys[GIdx].Workload);
      Entry.Add('rows', Keys[GIdx].Rows);
      Entry.Add('steps', Keys[GIdx].Steps);
      Entry.Add('n', N);
      Entry.Add('apply_us_min', Round(MinVal));
      Entry.Add('apply_us_p50', MedVal);
      Entry.Add('apply_us_max', Round(MaxVal));

      MedPhases := TJSONObject.Create;
      Entry.Add('phase_us_median', MedPhases);
      PhaseObj := AsObject(Field(AsObject(Field(GroupItems[0], 'apply')), 'phase_us'));
      for K := 0 to PhaseObj.Count - 1 do
      begin
        PhaseName := PhaseObj.Names[K];
        SetLength(PhaseVals, N);
        for I := 0 to N - 1 do
          PhaseVals[I] := Field(AsObject(Field(AsObject(Field(GroupItems[I], 'apply')), 'phase_us')), PhaseName).AsFloat;
        MedPhases.Add(PhaseName, MedianDouble(PhaseVals));
      end;

      Entry.Add('peak_rss_kib_median', MedianDouble(RssVals));
      Entry.Add('cpu_s_median', MedianDouble(CpuVals));
      if MedVal > 0 then
      begin
        if Keys[GIdx].Workload = 'bulk' then
          Thpt := Keys[GIdx].Rows * 1e6 / MedVal
        else
          Thpt := Keys[GIdx].Steps * 1e6 / MedVal;
        Entry.Add('throughput_per_second', Thpt);
      end
      else
        Entry.Add('throughput_per_second', TJSONNull.Create);
      Entry.Add('p95', TJSONNull.Create);
      Entry.Add('p99', TJSONNull.Create);
    end;
  except
    Result.Free;
    raise;
  end;
end;

{ TStressTestBase }

procedure TStressTestBase.InitEnv;
begin
  FBinary := GetEnvironmentVariable('MM_STRESS_BINARY');
  FStaging := GetEnvironmentVariable('MM_STRESS_EVIDENCE');
  FSelf := ExpandFileName(ParamStr(0));
  FProfile := GetEnvironmentVariable('MM_MIGRATION_C_PROFILE');
  if FProfile = '' then FProfile := 'smoke';
  FVersion := GetEnvironmentVariable('MM_EXPECT_SQLITE_VERSION');
  FSourceId := GetEnvironmentVariable('MM_EXPECT_SQLITE_SOURCE_ID');
  Must((FBinary <> '') and (FBinary = ExpandFileName(FBinary)) and FileExists(FBinary) and
       (FStaging <> '') and (FStaging = ExpandFileName(FStaging)) and DirectoryExists(FStaging) and
       ((FProfile = 'smoke') or (FProfile = 'full')) and
       (FVersion <> '') and (FSourceId <> '') and FileExists('/usr/bin/time'),
       'valid stress test environment');
end;

procedure TStressTestBase.Must(Condition: Boolean; const Msg: string);
begin
  if not Check(Condition, Msg) then
    raise Exception.Create(Msg);
end;

function TStressTestBase.MakeFixtureDir(const ParentDir: string): string;
var G: TGUID;
begin
  Must(CreateGUID(G) = 0, 'fixture GUID');
  Result := ParentDir + '/lab-migration-01-' + GUIDToString(G);
  Must(fpMkdir(PChar(Result), &700) = 0, 'create private fixture dir');
end;

procedure TStressTestBase.CleanupFixtureDir(const Dir: string);
const Suffixes: array[0..3] of string = ('', '-wal', '-shm', '-journal');
var I: Integer;
begin
  if (Dir = '') or not DirectoryExists(Dir) then Exit;
  for I := 0 to 3 do
    if FileExists(Dir + '/fixture.sqlite3' + Suffixes[I]) then
      Require(DeleteFile(Dir + '/fixture.sqlite3' + Suffixes[I]), 'cleanup fixture file');
  if FileExists(Dir + '/lab.owner') then
    Require(DeleteFile(Dir + '/lab.owner'), 'cleanup fixture marker');
  Require(RemoveDir(Dir), 'cleanup fixture dir');
end;

function TStressTestBase.PhysicalSizes(const DbPath: string): TJSONObject;
const
  Suffixes: array[0..3] of string = ('', '-wal', '-shm', '-journal');
  Keys: array[0..3] of string = ('main', '-wal', '-shm', '-journal');
var
  I: Integer;
  S: Stat;
  P: string;
begin
  Result := TJSONObject.Create;
  try
    for I := 0 to 3 do
    begin
      P := DbPath + Suffixes[I];
      if fpLstat(PChar(P), S) = 0 then
        Result.Add(Keys[I], Int64(S.st_size))
      else
        Result.Add(Keys[I], TJSONNull.Create);
    end;
  except
    Result.Free;
    raise;
  end;
end;

function TStressTestBase.VerifyDb(const DbPath, EvidenceDir, LabelText, Journal, Workload: string;
  Rows, Steps, Version, Allowed: Integer; out OracleUs: Int64): TJSONObject;
var
  P: TExternalProcess;
  Args: array of TRunArg;
  StartUs, EndUs: Int64;
  Code, I, ZeroLines: Integer;
  OutBuf, ErrBuf: RawByteString;
  HeapFile: string;
  HLines: TStringList;
begin
  HeapFile := EvidenceDir + '/' + LabelText + '.oracle.heap.log';
  SetLength(Args, 13);
  Args[0] := '/usr/bin/env';
  Args[1] := '-u';
  Args[2] := 'HEAPTRC';
  Args[3] := TRunArg('HEAPTRC=log=' + HeapFile);
  Args[4] := TRunArg(FSelf);
  Args[5] := '--snapshot';
  Args[6] := TRunArg(DbPath);
  Args[7] := TRunArg(Journal);
  Args[8] := TRunArg(Workload);
  Args[9] := TRunArg(IntToStr(Rows));
  Args[10] := TRunArg(IntToStr(Steps));
  Args[11] := TRunArg(IntToStr(Version));
  Args[12] := TRunArg(IntToStr(Allowed));

  QueryPerformanceMicroSeconds(StartUs);
  P := TExternalProcess.Create;
  try
    Must(P.Start(Args, '', ExtractFileDir(DbPath),
      RUN_PROCESS - [roStderrMerge] + [roStderrPipe, roCloseChildren]),
      LabelText + ': oracle start');
    Code := P.WaitFor(600000);
    if P.Running then
    begin
      P.Kill;
      P.WaitFor(5000);
    end;
    Require(P.CallbackFailures = [], LabelText + ': oracle callback failure');
    OutBuf := P.ReadAvailable;
    ErrBuf := P.ReadErrorAvailable;
    SaveText(EvidenceDir + '/' + LabelText + '.oracle.log', ErrBuf);
    Must((Code = 0) and (P.ExitCode = 0), LabelText + ': oracle exit ' + IntToStr(Code) + ' ' + string(ErrBuf));
  finally
    P.Free;
  end;
  QueryPerformanceMicroSeconds(EndUs);
  OracleUs := EndUs - StartUs;
  HLines := TStringList.Create;
  try
    HLines.Text := string(ReadText(HeapFile));
    ZeroLines := 0;
    for I := 0 to HLines.Count - 1 do
      if Trim(HLines[I]) = '0 unfreed memory blocks : 0' then
        Inc(ZeroLines);
    Must(ZeroLines = 1, LabelText + ': oracle HeapTrc zero');
  finally
    HLines.Free;
  end;
  Result := ParseObject(OutBuf);
  SaveText(EvidenceDir + '/' + LabelText + '.json', RawByteString(Result.FormatJSON + #10));
end;

function TStressTestBase.ParseBenchLog(const LogText, Action, Workload: string;
  ExpectedCache: Integer): TJSONObject;
var
  Lines, Parts: TStringList;
  Events: array of TPointEvent;
  Groups: array of array of TPointEvent;
  CurGroup: array of TPointEvent;
  I, J, N, NSql, Committed, Idle, ExpLen: Integer;
  ApplyUs, Spills, HeapAlloc, FinalVer, ExpFail, CommSteps, PrevStamp: Int64;
  SrcId, Line: string;
  PhaseTotals: TJSONObject;
  ExpKinds: array of Integer;
  PhaseNames: array of string;
  CurPhase: TJSONData;
  Delta: Int64;

  function OneVal(const Key: string): string;
  var K, Found: Integer; Prefix: string;
  begin
    Prefix := Key + '=';
    Found := 0;
    Result := '';
    for K := 0 to Lines.Count - 1 do
      if Pos(Prefix, Lines[K]) = 1 then
      begin
        Result := Copy(Lines[K], Length(Prefix) + 1, MaxInt);
        Inc(Found);
      end;
    Must(Found = 1, 'Missing/duplicate ' + Key);
  end;

begin
  Lines := TStringList.Create;
  Result := TJSONObject.Create;
  try
    try
      Lines.Text := LogText;
      Must((OneVal('BENCH_PASS') = Action) and (OneVal('SQLITE_VERSION') = FVersion),
        'Native action/version mismatch');
    Must((StrToInt(OneVal('CACHE_PAGES')) = ExpectedCache) and (StrToInt(OneVal('PAGE_SIZE')) = 4096),
      'Native page/cache mismatch');
    SrcId := OneVal('SQLITE_SOURCE_ID');
    Must(SrcId = FSourceId, 'Native source ID mismatch');
    Result.Add('source_id', SrcId);
    if Action = 'race' then
    begin
      Must(OneVal('REQUESTED_VFS') = 'unix', 'Race VFS request missing');
      Result.Add('requested_vfs', 'unix');
    end;
    if Action = 'baseline' then
      Exit;

    ApplyUs := StrToInt64(OneVal('APPLY_US'));
    CommSteps := StrToInt64(OneVal('COMMITTED_STEPS'));
    Spills := StrToInt64(OneVal('SPILLS'));
    HeapAlloc := StrToInt64(OneVal('PASCAL_HEAP_ALLOCATED'));
    FinalVer := StrToInt64(OneVal('FINAL_VERSION'));
    ExpFail := StrToInt64(OneVal('EXPECTED_FAILURE'));

    Result.Add('apply_us', ApplyUs);
    Result.Add('committed_steps', CommSteps);
    Result.Add('spills', Spills);
    Result.Add('pascal_heap_allocated', HeapAlloc);
    Result.Add('final_version', FinalVer);
    Result.Add('expected_failure', ExpFail);

    Must(ExpFail = Ord(Action = 'fail'), 'Wrong failure marker');
    Must((ApplyUs >= 0) and (Spills >= 0), 'Invalid counter');

    SetLength(Events, 0);
    Parts := TStringList.Create;
    try
      Parts.Delimiter := ',';
      Parts.StrictDelimiter := True;
      for I := 0 to Lines.Count - 1 do
      begin
        Line := Lines[I];
        if Pos('POINT=', Line) = 1 then
        begin
          Parts.DelimitedText := Copy(Line, 7, MaxInt);
          Require(Parts.Count = 4, 'Invalid POINT line');
          N := Length(Events);
          SetLength(Events, N + 1);
          Events[N].Kind := StrToInt(Parts[0]);
          Events[N].StmtNo := StrToInt(Parts[1]);
          Events[N].StampUs := StrToInt64(Parts[2]);
          Events[N].InTx := StrToInt(Parts[3]);
        end;
      end;
    finally
      Parts.Free;
    end;

    Must(Length(Events) > 0, 'Missing POINT events');
    PrevStamp := 0;
    for I := 0 to High(Events) do
    begin
      Must((Events[I].StampUs >= 0) and (Events[I].StampUs <= ApplyUs) and
           (Events[I].StampUs >= PrevStamp), 'Invalid event timing');
      PrevStamp := Events[I].StampUs;
    end;

    // Partition into completed groups and optional trailing incomplete group
    SetLength(Groups, 0);
    SetLength(CurGroup, 0);
    for I := 0 to High(Events) do
    begin
      if Events[I].Kind = PT_BEFORE_BEGIN then
        Must(Length(CurGroup) = 0, 'Unterminated previous group');
      N := Length(CurGroup);
      SetLength(CurGroup, N + 1);
      CurGroup[N] := Events[I];
      if (Events[I].Kind = PT_AFTER_COMMIT) or (Events[I].Kind = PT_IDLE_COMMIT) then
      begin
        N := Length(Groups);
        SetLength(Groups, N + 1);
        Groups[N] := CurGroup;
        SetLength(CurGroup, 0);
      end;
    end;

    if Workload = 'bulk' then
    begin
      NSql := 3;
      SetLength(ExpKinds, 13);
      ExpKinds[0] := PT_BEFORE_BEGIN; ExpKinds[1] := PT_AFTER_BEGIN;
      ExpKinds[2] := PT_AFTER_INSPECT; ExpKinds[3] := PT_BEFORE_SQL;
      ExpKinds[4] := PT_AFTER_SQL; ExpKinds[5] := PT_AFTER_SQL; ExpKinds[6] := PT_AFTER_SQL;
      ExpKinds[7] := PT_AFTER_CHECKS; ExpKinds[8] := PT_AFTER_VALIDATION;
      ExpKinds[9] := PT_AFTER_LEDGER; ExpKinds[10] := PT_AFTER_VERSION;
      ExpKinds[11] := PT_BEFORE_COMMIT; ExpKinds[12] := PT_AFTER_COMMIT;
      SetLength(PhaseNames, 12);
      PhaseNames[0] := 'begin'; PhaseNames[1] := 'inspect_before'; PhaseNames[2] := 'dispatch';
      PhaseNames[3] := 'ddl'; PhaseNames[4] := 'dml'; PhaseNames[5] := 'index';
      PhaseNames[6] := 'postconditions'; PhaseNames[7] := 'integrity'; PhaseNames[8] := 'ledger';
      PhaseNames[9] := 'version'; PhaseNames[10] := 'inspect_after'; PhaseNames[11] := 'commit';
    end
    else
    begin
      NSql := 1;
      SetLength(ExpKinds, 11);
      ExpKinds[0] := PT_BEFORE_BEGIN; ExpKinds[1] := PT_AFTER_BEGIN;
      ExpKinds[2] := PT_AFTER_INSPECT; ExpKinds[3] := PT_BEFORE_SQL;
      ExpKinds[4] := PT_AFTER_SQL;
      ExpKinds[5] := PT_AFTER_CHECKS; ExpKinds[6] := PT_AFTER_VALIDATION;
      ExpKinds[7] := PT_AFTER_LEDGER; ExpKinds[8] := PT_AFTER_VERSION;
      ExpKinds[9] := PT_BEFORE_COMMIT; ExpKinds[10] := PT_AFTER_COMMIT;
      SetLength(PhaseNames, 10);
      PhaseNames[0] := 'begin'; PhaseNames[1] := 'inspect_before'; PhaseNames[2] := 'dispatch';
      PhaseNames[3] := 'dml';
      PhaseNames[4] := 'postconditions'; PhaseNames[5] := 'integrity'; PhaseNames[6] := 'ledger';
      PhaseNames[7] := 'version'; PhaseNames[8] := 'inspect_after'; PhaseNames[9] := 'commit';
    end;

    PhaseTotals := TJSONObject.Create;
    Result.Add('phase_us', PhaseTotals);
    Committed := 0;
    Idle := 0;
    for I := 0 to High(Groups) do
    begin
      N := Length(Groups[I]);
      Must((Groups[I][0].InTx = 0) and (Groups[I][N - 1].InTx = 0), 'Outer transaction state');
      for J := 1 to N - 2 do
        Must(Groups[I][J].InTx = 1, 'Inner transaction state');

      if Groups[I][N - 1].Kind = PT_IDLE_COMMIT then
      begin
        Must((N = 4) and (Groups[I][0].Kind = PT_BEFORE_BEGIN) and
             (Groups[I][1].Kind = PT_AFTER_BEGIN) and (Groups[I][2].Kind = PT_AFTER_INSPECT),
             'Unexpected idle path');
        Inc(Idle);
        Continue;
      end;

      Must(N = Length(ExpKinds), 'Invalid completed step length');
      for J := 0 to N - 1 do
        Must(Groups[I][J].Kind = ExpKinds[J], 'Invalid completed step event order');
      for J := 0 to NSql - 1 do
        Must(Groups[I][4 + J].StmtNo = J + 1, 'Invalid SQL ordinal');
      for J := 0 to High(PhaseNames) do
      begin
        Delta := Groups[I][J + 1].StampUs - Groups[I][J].StampUs;
        CurPhase := PhaseTotals.Find(PhaseNames[J]);
        if CurPhase = nil then
          PhaseTotals.Add(PhaseNames[J], Delta)
        else
          CurPhase.AsInt64 := CurPhase.AsInt64 + Delta;
      end;
      Inc(Committed);
    end;

    Must((Committed = CommSteps) and (Idle = Ord(Action <> 'fail')), 'Step accounting mismatch');
    Must((Length(CurGroup) > 0) = (Action = 'fail'), 'Unexpected incomplete transaction');
    if Length(CurGroup) > 0 then
    begin
      ExpLen := 4 + NSql;
      Must(Length(CurGroup) = ExpLen, 'Failure group length');
      for J := 0 to ExpLen - 1 do
        Must(CurGroup[J].Kind = ExpKinds[J], 'Failure not at expected postcondition');
    end;
    except
      Result.Free;
      raise;
    end;
  finally
    Lines.Free;
  end;
end;

function TStressTestBase.RunBench(const RootDir, EvidenceDir, Action, Journal, Workload: string;
  Rows, Steps, CachePages: Integer): TJSONObject;
var
  P: TExternalProcess;
  Args: array of TRunArg;
  TimeFile, ResText: string;
  StartUs, EndUs: Int64;
  Code: Integer;
  OutBuf, ErrBuf: RawByteString;
  ResParts: TStringList;
  FS: TFormatSettings;
begin
  TimeFile := EvidenceDir + '/' + Action + '.resource.log';
  SetLength(Args, 17);
  Args[0] := '/usr/bin/env';
  Args[1] := '-u';
  Args[2] := 'MM_MIGRATION_LAB_ROOT';
  Args[3] := TRunArg('MM_MIGRATION_LAB_ROOT=' + RootDir);
  Args[4] := '/usr/bin/time';
  Args[5] := '-o';
  Args[6] := TRunArg(TimeFile);
  Args[7] := '-f';
  Args[8] := '%U %S %M';
  Args[9] := TRunArg(FBinary);
  Args[10] := TRunArg(Action);
  Args[11] := TRunArg(Journal);
  Args[12] := TRunArg(Workload);
  Args[13] := TRunArg(IntToStr(Rows));
  Args[14] := TRunArg(IntToStr(Steps));
  Args[15] := TRunArg(IntToStr(CachePages));
  // Trim to 16 elements
  SetLength(Args, 16);

  QueryPerformanceMicroSeconds(StartUs);
  P := TExternalProcess.Create;
  try
    Must(P.Start(Args, '', RootDir,
      RUN_PROCESS - [roStderrMerge] + [roStderrPipe, roCloseChildren]),
      Action + ': bench start');
    Code := P.WaitFor(600000);
    if P.Running then
    begin
      P.Kill;
      P.WaitFor(10000);
    end;
    Require(P.CallbackFailures = [], Action + ': bench callback failure');
    OutBuf := P.ReadAvailable;
    ErrBuf := P.ReadErrorAvailable;
    SaveText(EvidenceDir + '/' + Action + '.log', OutBuf);
    SaveText(EvidenceDir + '/' + Action + '.stderr.log', ErrBuf);
    Must((Code = 0) and (P.ExitCode = 0), 'Native ' + Action + ' exit ' + IntToStr(Code));
  finally
    P.Free;
  end;
  QueryPerformanceMicroSeconds(EndUs);

  Result := ParseBenchLog(string(OutBuf), Action, Workload, CachePages);
  try
    ResText := Trim(string(ReadText(TimeFile)));
    ResParts := TStringList.Create;
    try
      ResParts.Delimiter := ' ';
      ResParts.StrictDelimiter := False;
      ResParts.DelimitedText := ResText;
      Require(ResParts.Count = 3, 'Invalid /usr/bin/time output: ' + ResText);
      FS := DefaultFormatSettings;
      FS.DecimalSeparator := '.';
      Result.Add('wall_us', EndUs - StartUs);
      Result.Add('cpu_user_s', StrToFloat(ResParts[0], FS));
      Result.Add('cpu_system_s', StrToFloat(ResParts[1], FS));
      Result.Add('peak_rss_kib', StrToInt64(ResParts[2]));
    finally
      ResParts.Free;
    end;
  except
    Result.Free;
    raise;
  end;
end;

procedure TStressTestBase.CheckUnchangedSchema(BeforeState, AfterState: TJSONObject;
  const Workload: string);
var
  BSchema, ASchema, BFiltered, AFiltered, BLedger, ALedger, Row: TJSONArray;
  I: Integer;
  ObjName: string;
begin
  BSchema := AsArray(Field(BeforeState, 'schema'));
  ASchema := AsArray(Field(AfterState, 'schema'));
  if Workload = 'chain' then
    Must(JsonEqual(BSchema, ASchema), 'Chain schema changed')
  else
  begin
    BFiltered := TJSONArray.Create;
    AFiltered := TJSONArray.Create;
    try
      for I := 0 to BSchema.Count - 1 do
      begin
        Row := AsArray(BSchema.Items[I]);
        if Row.Items[1].AsString <> 'Item' then
          BFiltered.Add(Row.Clone);
      end;
      for I := 0 to ASchema.Count - 1 do
      begin
        Row := AsArray(ASchema.Items[I]);
        ObjName := Row.Items[1].AsString;
        if (ObjName <> 'Item') and (ObjName <> 'IX_Item_Score') then
          AFiltered.Add(Row.Clone);
      end;
      Must(JsonEqual(BFiltered, AFiltered), 'Unrelated schema changed');
    finally
      AFiltered.Free;
      BFiltered.Free;
    end;
  end;
  BLedger := AsArray(Field(BeforeState, 'ledger'));
  ALedger := AsArray(Field(AfterState, 'ledger'));
  Must(ALedger.Count >= BLedger.Count, 'Ledger shrank');
  for I := 0 to BLedger.Count - 1 do
    Must(JsonEqual(BLedger.Items[I], ALedger.Items[I]), 'Committed ledger prefix changed');
end;

function TStressTestBase.RunWorkloadCase(const Journal, Workload: string;
  Rows, Steps, RoundNo: Integer; FailureCase: Boolean): TJSONObject;
const CACHE = 10000;
var
  CaseName, EvDir, RootDir, DbPath: string;
  SeedUs, OracleUs, RecoveryUs, DummyUs: Int64;
  Partial, InitialAllowed: Integer;
  BaseRes, FailedRes, MeasuredRes, ReplayRes: TJSONObject;
  BeforeState, RecState, PriorState, AfterState, ReplayState, ExpectedAllowed: TJSONObject;
  SizeBefore, SizeAfter: TJSONObject;
begin
  CaseName := Journal + '-' + Workload + '-' + IntToStr(Rows) + '-' + IntToStr(Steps) + '-' + IntToStr(RoundNo);
  if FailureCase then CaseName := CaseName + '-failure';
  EvDir := FStaging + '/' + CaseName;
  EnsureDir700(EvDir);
  RootDir := MakeFixtureDir(FStaging);

  BaseRes := nil; FailedRes := nil; MeasuredRes := nil; ReplayRes := nil;
  BeforeState := nil; RecState := nil; PriorState := nil; AfterState := nil;
  ReplayState := nil; ExpectedAllowed := nil; SizeBefore := nil; SizeAfter := nil;
  RecoveryUs := -1;
  try
    InitialAllowed := Ord(not FailureCase);
    SeedUs := SeedStressFixture(RootDir, Journal, Rows, InitialAllowed);
    DbPath := RootDir + '/fixture.sqlite3';
    BaseRes := RunBench(RootDir, EvDir, 'baseline', Journal, Workload, Rows, Steps, CACHE);
    BeforeState := VerifyDb(DbPath, EvDir, 'before', Journal, Workload, Rows, Steps, 1, InitialAllowed, DummyUs);
    SizeBefore := PhysicalSizes(DbPath);

    if FailureCase then
    begin
      FailedRes := RunBench(RootDir, EvDir, 'fail', Journal, Workload, Rows, Steps, CACHE);
      if Workload = 'bulk' then Partial := 1 else Partial := 2;
      RecState := VerifyDb(DbPath, EvDir, 'failed', Journal, Workload, Rows, Steps, Partial, 0, RecoveryUs);
      Must(Field(FailedRes, 'committed_steps').AsInt64 = Partial - 1, 'Wrong partial commit count');
      if Workload = 'bulk' then
        Must(JsonEqual(RecState, BeforeState), 'Rollback changed physical schema or logical state')
      else
        CheckUnchangedSchema(BeforeState, RecState, Workload);
      AllowStressMigration(DbPath);
      PriorState := VerifyDb(DbPath, EvDir, 'allowed', Journal, Workload, Rows, Steps, Partial, 1, DummyUs);
      ExpectedAllowed := AsObject(RecState.Clone);
      ExpectedAllowed.Integers['allowed'] := 1;
      Must(JsonEqual(PriorState, ExpectedAllowed), 'Unexpected gate mutation');
    end
    else
    begin
      Partial := 1;
      PriorState := AsObject(BeforeState.Clone);
    end;

    MeasuredRes := RunBench(RootDir, EvDir, 'apply', Journal, Workload, Rows, Steps, CACHE);
    Must(Field(MeasuredRes, 'committed_steps').AsInt64 = Steps + 1 - Partial, 'Missing commits');
    AfterState := VerifyDb(DbPath, EvDir, 'after', Journal, Workload, Rows, Steps, Steps + 1, 1, OracleUs);
    CheckUnchangedSchema(PriorState, AfterState, Workload);
    SizeAfter := PhysicalSizes(DbPath);

    ReplayRes := RunBench(RootDir, EvDir, 'replay', Journal, Workload, Rows, Steps, CACHE);
    Must(Field(ReplayRes, 'committed_steps').AsInt64 = 0, 'Replay committed a migration');
    ReplayState := VerifyDb(DbPath, EvDir, 'replay', Journal, Workload, Rows, Steps, Steps + 1, 1, DummyUs);
    Must(JsonEqual(ReplayState, AfterState), 'Replay changed database');

    Result := TJSONObject.Create;
    try
      Result.Add('name', CaseName);
      Result.Add('journal', Journal);
      Result.Add('workload', Workload);
      Result.Add('rows', Rows);
      Result.Add('steps', Steps);
      Result.Add('round', RoundNo);
      Result.Add('failure_case', FailureCase);
      Result.Add('seed_us', SeedUs);
      Result.Add('oracle_us', OracleUs);
      if RecoveryUs >= 0 then Result.Add('recovery_oracle_us', RecoveryUs)
      else Result.Add('recovery_oracle_us', TJSONNull.Create);
      Result.Add('size_before', SizeBefore); SizeBefore := nil;
      Result.Add('size_after', SizeAfter); SizeAfter := nil;
      if FailedRes <> nil then
      begin
        Result.Add('failed', FailedRes);
        FailedRes := nil;
      end
      else Result.Add('failed', TJSONNull.Create);
      Result.Add('apply', MeasuredRes); MeasuredRes := nil;
      Result.Add('replay', ReplayRes); ReplayRes := nil;
      Result.Add('verified', True);
      SaveText(EvDir + '/result.json', RawByteString(Result.FormatJSON + #10));
    except
      Result.Free;
      raise;
    end;
    WriteLn('MM_NATIVE_STRESS_CASE name=', CaseName, ' apply_us=',
      Field(AsObject(Field(Result, 'apply')), 'apply_us').AsInt64, ' result=PASS');
  finally
    BaseRes.Free; FailedRes.Free; MeasuredRes.Free; ReplayRes.Free;
    BeforeState.Free; RecState.Free; PriorState.Free; AfterState.Free;
    ReplayState.Free; ExpectedAllowed.Free; SizeBefore.Free; SizeAfter.Free;
    CleanupFixtureDir(RootDir);
  end;
end;

function TStressTestBase.RunSpillCase(const Journal: string; Rows: Integer): TJSONObject;
const CACHE = 64;
var
  CaseName, EvDir, RootDir, DbPath, Line: string;
  BaseRes, RetryRes, ReplayRes: TJSONObject;
  BeforeState, RecState, AfterState, ReplayState, AtMarker, AfterKill: TJSONObject;
  P: TExternalProcess;
  Args: array of TRunArg;
  Transcript, Chunk, ErrBuf: RawByteString;
  Marked: Boolean;
  Spilled, Code, I: Integer;
  StartUs, NowUs, DeadlineUs, DummyUs, RecUs: Int64;
  LastNL: SizeInt;
  Lines: TStringList;
  SidecarSize: Int64;
begin
  CaseName := 'spill-' + Journal + '-' + IntToStr(Rows);
  EvDir := FStaging + '/' + CaseName;
  EnsureDir700(EvDir);
  RootDir := MakeFixtureDir(FStaging);
  BaseRes := nil; RetryRes := nil; ReplayRes := nil;
  BeforeState := nil; RecState := nil; AfterState := nil; ReplayState := nil;
  AtMarker := nil; AfterKill := nil;
  try
    SeedStressFixture(RootDir, Journal, Rows, 1);
    DbPath := RootDir + '/fixture.sqlite3';
    BaseRes := RunBench(RootDir, EvDir, 'baseline', Journal, 'bulk', Rows, 1, CACHE);
    BeforeState := VerifyDb(DbPath, EvDir, 'before', Journal, 'bulk', Rows, 1, 1, 1, DummyUs);

    SetLength(Args, 11);
    Args[0] := '/usr/bin/env';
    Args[1] := '-u';
    Args[2] := 'MM_MIGRATION_LAB_ROOT';
    Args[3] := TRunArg('MM_MIGRATION_LAB_ROOT=' + RootDir);
    Args[4] := TRunArg(FBinary);
    Args[5] := 'crash';
    Args[6] := TRunArg(Journal);
    Args[7] := 'bulk';
    Args[8] := TRunArg(IntToStr(Rows));
    Args[9] := '1';
    Args[10] := TRunArg(IntToStr(CACHE));

    Transcript := '';
    Marked := False;
    Spilled := 0;
    Code := -1;
    QueryPerformanceMicroSeconds(StartUs);
    DeadlineUs := StartUs + 180000000;

    P := TExternalProcess.Create;
    try
      Must(P.Start(Args, '', RootDir,
        RUN_PROCESS - [roStderrMerge] + [roStdinPipe, roStderrPipe, roCloseChildren]),
        CaseName + ': spill crash start');
      try
        while not Marked do
        begin
          Chunk := P.ReadAvailable;
          if Chunk <> '' then
          begin
            Transcript := Transcript + Chunk;
            Require(Length(Transcript) < 1024 * 1024, CaseName + ': transcript too large');
            LastNL := Length(Transcript);
            while (LastNL > 0) and (Transcript[LastNL] <> #10) do Dec(LastNL);
            if LastNL > 0 then
            begin
              Lines := TStringList.Create;
              try
                Lines.Text := string(Copy(Transcript, 1, LastNL));
                for I := 0 to Lines.Count - 1 do
                begin
                  Line := TrimRight(Lines[I]);
                  if Pos('SPILL_READY=', Line) = 1 then
                  begin
                    Spilled := StrToInt(Copy(Line, 13, MaxInt));
                    Marked := True;
                    Break;
                  end;
                end;
              finally
                Lines.Free;
              end;
            end;
          end
          else
          begin
            if not P.Running then
              Must(False, CaseName + ': child exited before SPILL_READY');
            QueryPerformanceMicroSeconds(NowUs);
            Require(NowUs < DeadlineUs, CaseName + ': SPILL_READY timeout');
            SleepHiRes(1);
          end;
        end;

        Must(Spilled > 0, CaseName + ': no dirty page spill observed');
        Must((Pos('SQLITE_VERSION=' + FVersion + #10, string(Transcript)) > 0) and
             (Pos('CACHE_PAGES=64'#10, string(Transcript)) > 0),
             CaseName + ': crash runtime profile');
        AtMarker := PhysicalSizes(DbPath);
        if Journal = 'wal' then
        begin
          if Field(AtMarker, '-wal').JSONType = jtNull then SidecarSize := 0
          else SidecarSize := Field(AtMarker, '-wal').AsInt64;
          Must(SidecarSize > 32, CaseName + ': no spilled WAL frames');
        end
        else
        begin
          if Field(AtMarker, '-journal').JSONType = jtNull then SidecarSize := 0
          else SidecarSize := Field(AtMarker, '-journal').AsInt64;
          Must(SidecarSize > 512, CaseName + ': no rollback journal');
        end;
        Must(P.Running, CaseName + ': child not alive');
        P.Kill;
        Code := P.WaitFor(30000);
        Require(P.CallbackFailures = [], CaseName + ': callback failure');
        Must((Code = -SIGKILL) and (P.ExitCode = -SIGKILL), CaseName + ': not SIGKILL');
      finally
        if P.Running then
        begin
          P.Kill;
          P.WaitFor(30000);
        end;
        Transcript := Transcript + P.ReadAvailable;
        ErrBuf := P.ReadErrorAvailable;
        SaveText(EvDir + '/crash.log', Transcript);
        SaveText(EvDir + '/crash.stderr.log', ErrBuf);
      end;
    finally
      P.Free;
    end;

    AfterKill := PhysicalSizes(DbPath);
    RecState := VerifyDb(DbPath, EvDir, 'recovered', Journal, 'bulk', Rows, 1, 1, 1, RecUs);
    Must(JsonEqual(RecState, BeforeState), CaseName + ': spill crash failed rollback');
    RetryRes := RunBench(RootDir, EvDir, 'apply', Journal, 'bulk', Rows, 1, CACHE);
    Must(Field(RetryRes, 'committed_steps').AsInt64 = 1, CaseName + ': spill retry failed');
    AfterState := VerifyDb(DbPath, EvDir, 'after', Journal, 'bulk', Rows, 1, 2, 1, DummyUs);
    CheckUnchangedSchema(BeforeState, AfterState, 'bulk');
    ReplayRes := RunBench(RootDir, EvDir, 'replay', Journal, 'bulk', Rows, 1, CACHE);
    ReplayState := VerifyDb(DbPath, EvDir, 'replay', Journal, 'bulk', Rows, 1, 2, 1, DummyUs);
    Must((Field(ReplayRes, 'committed_steps').AsInt64 = 0) and JsonEqual(ReplayState, AfterState),
      CaseName + ': spill replay');

    Result := TJSONObject.Create;
    try
      Result.Add('name', CaseName);
      Result.Add('journal', Journal);
      Result.Add('rows', Rows);
      Result.Add('cache_pages', CACHE);
      Result.Add('spill_pages', Spilled);
      Result.Add('returncode', Code);
      Result.Add('sizes_at_marker', AtMarker); AtMarker := nil;
      Result.Add('sizes_after_kill', AfterKill); AfterKill := nil;
      Result.Add('recovery_oracle_us', RecUs);
      Result.Add('retry', RetryRes); RetryRes := nil;
      Result.Add('verified', True);
      SaveText(EvDir + '/result.json', RawByteString(Result.FormatJSON + #10));
    except
      Result.Free;
      raise;
    end;
    WriteLn('MM_NATIVE_SPILL_CASE name=', CaseName, ' spill_pages=', Spilled, ' result=PASS');
  finally
    BaseRes.Free; RetryRes.Free; ReplayRes.Free;
    BeforeState.Free; RecState.Free; AfterState.Free; ReplayState.Free;
    AtMarker.Free; AfterKill.Free;
    CleanupFixtureDir(RootDir);
  end;
end;

function TStressTestBase.RunRaceCase(const Journal: string; Rows, Workers: Integer;
  Shared: Boolean): TJSONObject;
const CACHE = 10000;
var
  CaseName, EvDir, DbEvDir, Line: string;
  DbCount, I, J, Code: Integer;
  Roots, Dbs: array of string;
  States: array of TJSONObject;
  Procs: array of TExternalProcess;
  Transcripts: array of RawByteString;
  Args: array of TRunArg;
  Marked: Boolean;
  Chunk, ErrBuf: RawByteString;
  StartUs, EndUs, DeadlineUs, NowUs, DummyUs, TotalCommits: Int64;
  LastNL: SizeInt;
  Lines: TStringList;
  MetricsArr: TJSONArray;
  BaseRes, Metric, AfterState: TJSONObject;
begin
  if Shared then CaseName := 'race-' + Journal + '-shared-' + IntToStr(Workers)
  else CaseName := 'race-' + Journal + '-independent-' + IntToStr(Workers);
  EvDir := FStaging + '/' + CaseName;
  EnsureDir700(EvDir);
  if Shared then DbCount := 1 else DbCount := Workers;

  SetLength(Roots, DbCount);
  SetLength(Dbs, DbCount);
  SetLength(States, DbCount);
  SetLength(Procs, Workers);
  SetLength(Transcripts, Workers);
  for I := 0 to DbCount - 1 do States[I] := nil;
  for I := 0 to Workers - 1 do Procs[I] := nil;

  MetricsArr := TJSONArray.Create;
  try
    try
      for I := 0 to DbCount - 1 do
      begin
        Roots[I] := MakeFixtureDir(FStaging);
        DbEvDir := EvDir + '/db-' + IntToStr(I);
        EnsureDir700(DbEvDir);
        SeedStressFixture(Roots[I], Journal, Rows, 1);
        Dbs[I] := Roots[I] + '/fixture.sqlite3';
        BaseRes := RunBench(Roots[I], DbEvDir, 'baseline', Journal, 'bulk', Rows, 1, CACHE);
        BaseRes.Free;
        States[I] := VerifyDb(Dbs[I], DbEvDir, 'before', Journal, 'bulk', Rows, 1, 1, 1, DummyUs);
      end;

      // Start all workers and wait for RACE_READY barrier on each
      for I := 0 to Workers - 1 do
      begin
        if Shared then J := 0 else J := I;
        SetLength(Args, 11);
        Args[0] := '/usr/bin/env';
        Args[1] := '-u';
        Args[2] := 'MM_MIGRATION_LAB_ROOT';
        Args[3] := TRunArg('MM_MIGRATION_LAB_ROOT=' + Roots[J]);
        Args[4] := TRunArg(FBinary);
        Args[5] := 'race';
        Args[6] := TRunArg(Journal);
        Args[7] := 'bulk';
        Args[8] := TRunArg(IntToStr(Rows));
        Args[9] := '1';
        Args[10] := TRunArg(IntToStr(CACHE));

        Procs[I] := TExternalProcess.Create;
        Must(Procs[I].Start(Args, '', Roots[J],
          RUN_PROCESS - [roStderrMerge] + [roStdinPipe, roStderrPipe, roCloseChildren]),
          CaseName + ': worker ' + IntToStr(I) + ' start');

        Transcripts[I] := '';
        Marked := False;
        QueryPerformanceMicroSeconds(StartUs);
        DeadlineUs := StartUs + 180000000;
        while not Marked do
        begin
          Chunk := Procs[I].ReadAvailable;
          if Chunk <> '' then
          begin
            Transcripts[I] := Transcripts[I] + Chunk;
            LastNL := Length(Transcripts[I]);
            while (LastNL > 0) and (Transcripts[I][LastNL] <> #10) do Dec(LastNL);
            if LastNL > 0 then
            begin
              Lines := TStringList.Create;
              try
                Lines.Text := string(Copy(Transcripts[I], 1, LastNL));
                for Code := 0 to Lines.Count - 1 do
                begin
                  Line := TrimRight(Lines[Code]);
                  if Pos('RACE_READY', Line) = 1 then
                  begin
                    Must(Line = 'RACE_READY', CaseName + ': wrong barrier marker');
                    Marked := True;
                    Break;
                  end;
                end;
              finally
                Lines.Free;
              end;
            end;
          end
          else
          begin
            if not Procs[I].Running then
              Must(False, CaseName + ': worker exited before RACE_READY');
            QueryPerformanceMicroSeconds(NowUs);
            Require(NowUs < DeadlineUs, CaseName + ': RACE_READY timeout');
            SleepHiRes(1);
          end;
        end;
      end;

      // Release all workers simultaneously
      QueryPerformanceMicroSeconds(StartUs);
      for I := 0 to Workers - 1 do
        Must(Procs[I].WriteAndCloseStdin('go'#10), CaseName + ': release worker ' + IntToStr(I));

      // Wait for all workers (TExternalProcess drains each child's pipes in its own thread!)
      for I := 0 to Workers - 1 do
      begin
        Code := Procs[I].WaitFor(600000);
        if Procs[I].Running then
        begin
          Procs[I].Kill;
          Procs[I].WaitFor(30000);
        end;
        Require(Procs[I].CallbackFailures = [], CaseName + ': worker callback failure');
        Transcripts[I] := Transcripts[I] + Procs[I].ReadAvailable;
        ErrBuf := Procs[I].ReadErrorAvailable;
        SaveText(EvDir + '/worker-' + IntToStr(I) + '.log', Transcripts[I]);
        SaveText(EvDir + '/worker-' + IntToStr(I) + '.stderr.log', ErrBuf);
        Must((Code = 0) and (Procs[I].ExitCode = 0),
          CaseName + ': worker ' + IntToStr(I) + ' exit ' + IntToStr(Code));
      end;
      QueryPerformanceMicroSeconds(EndUs);

      TotalCommits := 0;
      for I := 0 to Workers - 1 do
      begin
        Metric := ParseBenchLog(string(Transcripts[I]), 'race', 'bulk', CACHE);
        Inc(TotalCommits, Field(Metric, 'committed_steps').AsInt64);
        MetricsArr.Add(Metric);
      end;
      Must(TotalCommits = DbCount, CaseName + ': duplicate or missing migration commits');

      for I := 0 to DbCount - 1 do
      begin
        AfterState := VerifyDb(Dbs[I], EvDir + '/db-' + IntToStr(I), 'after',
          Journal, 'bulk', Rows, 1, 2, 1, DummyUs);
        try
          CheckUnchangedSchema(States[I], AfterState, 'bulk');
        finally
          AfterState.Free;
        end;
      end;

      Result := TJSONObject.Create;
      try
        Result.Add('name', CaseName);
        Result.Add('journal', Journal);
        Result.Add('rows_per_database', Rows);
        Result.Add('workers', Workers);
        Result.Add('shared_database', Shared);
        Result.Add('wall_us', EndUs - StartUs);
        Result.Add('worker_metrics', MetricsArr); MetricsArr := nil;
        Result.Add('verified', True);
        SaveText(EvDir + '/result.json', RawByteString(Result.FormatJSON + #10));
      except
        Result.Free;
        raise;
      end;
      WriteLn('MM_NATIVE_RACE_CASE name=', CaseName, ' wall_us=', EndUs - StartUs, ' result=PASS');
    finally
      for I := 0 to Workers - 1 do
        if Procs[I] <> nil then
        begin
          if Procs[I].Running then
          begin
            Procs[I].Kill;
            Procs[I].WaitFor(30000);
          end;
          Procs[I].Free;
        end;
      for I := 0 to DbCount - 1 do
      begin
        States[I].Free;
        CleanupFixtureDir(Roots[I]);
      end;
    end;
  finally
    MetricsArr.Free;
  end;
end;

{ TStressWorkloadsTests }

procedure TStressWorkloadsTests.WorkloadsAndFailureRetry;
var
  BulkSizes, ChainSizes: array of Integer;
  Reps, J, I, R, FailBulkRows, ExpectedCount: Integer;
  Journal: string;
  Results, Summary: TJSONArray;
begin
  InitEnv;
  if FProfile = 'full' then
  begin
    SetLength(BulkSizes, 5);
    BulkSizes[0] := 1000; BulkSizes[1] := 10000; BulkSizes[2] := 100000;
    BulkSizes[3] := 1000000; BulkSizes[4] := 5000000;
    SetLength(ChainSizes, 5);
    ChainSizes[0] := 1; ChainSizes[1] := 10; ChainSizes[2] := 50;
    ChainSizes[3] := 100; ChainSizes[4] := 500;
    Reps := 3;
    FailBulkRows := 100000;
    ExpectedCount := 64;
  end
  else
  begin
    SetLength(BulkSizes, 2);
    BulkSizes[0] := 1000; BulkSizes[1] := 10000;
    SetLength(ChainSizes, 2);
    ChainSizes[0] := 1; ChainSizes[1] := 10;
    Reps := 1;
    FailBulkRows := 10000;
    ExpectedCount := 12;
  end;

  Results := TJSONArray.Create;
  try
    for J := 0 to 1 do
    begin
      if J = 0 then Journal := 'delete' else Journal := 'wal';
      for I := 0 to High(BulkSizes) do
        for R := 0 to Reps - 1 do
          Results.Add(RunWorkloadCase(Journal, 'bulk', BulkSizes[I], 1, R, False));
      for I := 0 to High(ChainSizes) do
        for R := 0 to Reps - 1 do
          Results.Add(RunWorkloadCase(Journal, 'chain', 3, ChainSizes[I], R, False));
      Results.Add(RunWorkloadCase(Journal, 'bulk', FailBulkRows, 1, 0, True));
      Results.Add(RunWorkloadCase(Journal, 'chain', 3, 10, 0, True));
    end;
    Must(Results.Count = ExpectedCount, 'Incomplete workload campaign');
    SaveText(FStaging + '/benchmark-results.json', RawByteString(Results.FormatJSON + #10));
    Summary := BuildBenchmarkSummary(Results);
    try
      SaveText(FStaging + '/benchmark-summary.json', RawByteString(Summary.FormatJSON + #10));
    finally
      Summary.Free;
    end;
  finally
    Results.Free;
  end;
end;

{ TStressSpillCrashTests }

procedure TStressSpillCrashTests.SpillCrashDelete;
var Res: TJSONObject; Rows: Integer;
begin
  InitEnv;
  if FProfile = 'full' then Rows := 1000000 else Rows := 10000;
  Res := RunSpillCase('delete', Rows);
  Res.Free;
end;

procedure TStressSpillCrashTests.SpillCrashWal;
var Res: TJSONObject; Rows: Integer;
begin
  InitEnv;
  if FProfile = 'full' then Rows := 1000000 else Rows := 10000;
  Res := RunSpillCase('wal', Rows);
  Res.Free;
end;

{ TStressConcurrencyTests }

procedure TStressConcurrencyTests.RaceDelete;
var
  WorkerCounts: array of Integer;
  I, Rows: Integer;
  Res: TJSONObject;
begin
  InitEnv;
  if FProfile = 'full' then
  begin
    SetLength(WorkerCounts, 3);
    WorkerCounts[0] := 2; WorkerCounts[1] := 4; WorkerCounts[2] := 8;
    Rows := 100000;
  end
  else
  begin
    SetLength(WorkerCounts, 1);
    WorkerCounts[0] := 2;
    Rows := 1000;
  end;
  for I := 0 to High(WorkerCounts) do
  begin
    Res := RunRaceCase('delete', Rows, WorkerCounts[I], True); Res.Free;
    Res := RunRaceCase('delete', Rows, WorkerCounts[I], False); Res.Free;
  end;
end;

procedure TStressConcurrencyTests.RaceWal;
var
  WorkerCounts: array of Integer;
  I, Rows: Integer;
  Res: TJSONObject;
begin
  InitEnv;
  if FProfile = 'full' then
  begin
    SetLength(WorkerCounts, 3);
    WorkerCounts[0] := 2; WorkerCounts[1] := 4; WorkerCounts[2] := 8;
    Rows := 100000;
  end
  else
  begin
    SetLength(WorkerCounts, 1);
    WorkerCounts[0] := 2;
    Rows := 1000;
  end;
  for I := 0 to High(WorkerCounts) do
  begin
    Res := RunRaceCase('wal', Rows, WorkerCounts[I], True); Res.Free;
    Res := RunRaceCase('wal', Rows, WorkerCounts[I], False); Res.Free;
  end;
end;

{ Suites }

procedure TStressWorkloadsSuite.Workloads;
begin
  AddCase(TStressWorkloadsTests);
end;

procedure TStressSpillSuite.SpillCrash;
begin
  AddCase(TStressSpillCrashTests);
end;

procedure TStressRaceSuite.ConcurrencyRace;
begin
  AddCase(TStressConcurrencyTests);
end;

procedure TStressAllSuite.Workloads;
begin
  AddCase(TStressWorkloadsTests);
end;

procedure TStressAllSuite.SpillCrash;
begin
  AddCase(TStressSpillCrashTests);
end;

procedure TStressAllSuite.ConcurrencyRace;
begin
  AddCase(TStressConcurrencyTests);
end;

procedure WriteProvenance(const StagingDir, Binary, Profile: string);
var
  FreeB, ReqB: Int64;
  Rt, Obj: TJSONObject;
begin
  FreeB := FreeBytesOnFs(StagingDir);
  if Profile = 'full' then ReqB := Int64(5) * 1024 * 1024 * 1024
  else ReqB := Int64(512) * 1024 * 1024;
  Require(FreeB >= ReqB, 'Insufficient free space for synthetic fixture');
  Rt := StressOracleRuntime;
  Obj := TJSONObject.Create;
  try
    Obj.Add('profile', Profile);
    Obj.Add('sqlite', Field(Rt, 'sqlite').AsString);
    Obj.Add('oracle_source_id', Field(Rt, 'sqlite_source_id').AsString);
    Obj.Add('binary_sha256', string(Sha256(ReadText(Binary))));
    Obj.Add('filesystem_free_bytes', FreeB);
    Obj.Add('cache_pages', 10000);
    Obj.Add('seed_payload_bytes', 128);
    Obj.Add('full_repetitions', 3);
    Obj.Add('synchronous', 'FULL');
    Obj.Add('page_size', 4096);
    SaveText(StagingDir + '/provenance.json', RawByteString(Obj.FormatJSON + #10));
  finally
    Obj.Free;
    Rt.Free;
  end;
end;

procedure CollectSummaryFiles(const StagingDir, Prefix, OutFile: string);
var
  SR: TSearchRec;
  Arr: TJSONArray;
  ResPath: string;
begin
  Arr := TJSONArray.Create;
  try
    if FindFirst(IncludeTrailingPathDelimiter(StagingDir) + Prefix + '*', faDirectory, SR) = 0 then
    try
      repeat
        if (SR.Name = '.') or (SR.Name = '..') then Continue;
        ResPath := IncludeTrailingPathDelimiter(StagingDir) + SR.Name + '/result.json';
        if FileExists(ResPath) then
          Arr.Add(ParseObject(ReadText(ResPath)));
      until FindNext(SR) <> 0;
    finally
      FindClose(SR);
    end;
    SaveText(StagingDir + '/' + OutFile, RawByteString(Arr.FormatJSON + #10));
  finally
    Arr.Free;
  end;
end;

function RunSuite(Suite: TSynTestsLogged): Integer;
var Good: Boolean;
begin
  try
    Good := Suite.Run;
    WriteLn('STRESS_RESULT assertions=', Suite.Assertions, ' failed=', Suite.AssertionsFailed,
      ' cases_failed=', Suite.FailedCount);
    if not Good or (Suite.Assertions = 0) or (Suite.AssertionsFailed <> 0) or
       (Suite.FailedCount <> 0) then
      Result := 1
    else
      Result := 0;
  finally
    Suite.Free;
  end;
end;

var
  O: TJSONObject;
  Mode, StagingDir, BinPath, Profile, SrcId: string;
begin
  fpUmask(&077);
  try
    if (ParamCount = 8) and (ParamStr(1) = '--snapshot') then
    begin
      O := StressSnapshot(ParamStr(2), ParamStr(3), ParamStr(4),
        StrToInt(ParamStr(5)), StrToInt(ParamStr(6)), StrToInt(ParamStr(7)), StrToInt(ParamStr(8)));
      try WriteLn(O.AsJSON); finally O.Free; end;
    end
    else if (ParamCount = 1) and (ParamStr(1) = '--runtime') then
    begin
      O := StressOracleRuntime;
      try WriteLn(O.AsJSON); finally O.Free; end;
    end
    else if (ParamCount = 0) or ((ParamCount = 1) and
      ((ParamStr(1) = '--all') or (ParamStr(1) = '--workloads') or
       (ParamStr(1) = '--spill') or (ParamStr(1) = '--race'))) then
    begin
      RunFromSynTests := True;
      if ParamCount = 0 then Mode := '--all' else Mode := ParamStr(1);
      StagingDir := GetEnvironmentVariable('MM_STRESS_EVIDENCE');
      BinPath := GetEnvironmentVariable('MM_STRESS_BINARY');
      Profile := GetEnvironmentVariable('MM_MIGRATION_C_PROFILE');
      if Profile = '' then Profile := 'smoke';
      SrcId := GetEnvironmentVariable('MM_EXPECT_SQLITE_SOURCE_ID');
      if (StagingDir <> '') and (BinPath <> '') then
        WriteProvenance(StagingDir, BinPath, Profile);

      if Mode = '--workloads' then
        ExitCode := RunSuite(TStressWorkloadsSuite.Create('Migration Manager - native stress workloads'))
      else if Mode = '--spill' then
      begin
        ExitCode := RunSuite(TStressSpillSuite.Create('Migration Manager - native spill crash'));
        if (ExitCode = 0) and (StagingDir <> '') then
          CollectSummaryFiles(StagingDir, 'spill-', 'spill-summary.json');
      end
      else if Mode = '--race' then
      begin
        ExitCode := RunSuite(TStressRaceSuite.Create('Migration Manager - native concurrency races'));
        if (ExitCode = 0) and (StagingDir <> '') then
          CollectSummaryFiles(StagingDir, 'race-', 'race-summary.json');
      end
      else
      begin
        ExitCode := RunSuite(TStressAllSuite.Create('Migration Manager - native stress & concurrency'));
        if (ExitCode = 0) and (StagingDir <> '') then
        begin
          CollectSummaryFiles(StagingDir, 'spill-', 'spill-summary.json');
          CollectSummaryFiles(StagingDir, 'race-', 'race-summary.json');
          if SrcId <> '' then
            VerifyAllRuntimeLogs(StagingDir, SrcId);
        end;
      end;
    end
    else
      ExitCode := 2;
  except
    on E: Exception do
    begin
      WriteLn(StdErr, 'STRESS_FATAL: ', E.ClassName, ': ', E.Message);
      ExitCode := 1;
    end;
  end;
end.
