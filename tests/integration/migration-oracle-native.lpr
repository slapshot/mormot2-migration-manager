program MigrationOracleNative;

{$mode delphi}{$H+}{$B-}

uses
  cthreads, SysUtils, Classes, BaseUnix, fpjson, jsonparser,
  mormot.core.base, mormot.core.os, mormot.core.test, mormot.crypt.core,
  mmigration.oracle.sqlite;

const
  // Independently computed fixed vectors for the exact published fixture,
  // using decimal UTF-8 byte length + colon framing and SHA-256.
  STEP_HASH = '7aa220776853eb18d956ab2c774745acf1ddaef2d91fd08990cee69e8495fd48';
  BASE_HASH = '836a81f7552704401de215403cc6fdab93825dd8ae3b1d7a6ffca96dd11777f8';
  // Public ledger contract, not obtained from the engine.
  LEDGER_DDL = 'CREATE TABLE SchemaMigration(ToVersion INTEGER PRIMARY KEY,'+
    'FromVersion INTEGER NOT NULL,MigrationId TEXT NOT NULL UNIQUE,'+
    'DefinitionHash TEXT NOT NULL,AppliedAtUtc TEXT NOT NULL,'+
    'DurationMs INTEGER NOT NULL CHECK(DurationMs>=0),'+
    'BuildId TEXT NOT NULL,CHECK(FromVersion<=ToVersion)) STRICT';
  CRASH_PHASES: array[0..7] of string = (
    'before-ddl', 'after-ddl', 'after-dml', 'after-validation',
    'after-ledger', 'after-version', 'before-commit', 'after-commit'
  );

type
  TPhysicalOracleBase = class(TSynTestCase)
  protected
    FBinary, FEvidence, FFixture, FSelf, FVersion, FSourceId: string;
    procedure InitEnv(out Root: string);
    procedure Must(Condition: Boolean; const Msg: string);
    function RunChildWithBinary(const Bin, ExtraEnvVar, ExtraEnvVal: string;
      const Args: array of TRunArg; const LabelText: string;
      Native: Boolean = True): RawByteString;
    function RunChild(const Args: array of TRunArg; const LabelText: string;
      Native: Boolean = True): RawByteString;
    function ActionFor(const Bin, Name, Journal, LabelPrefix, RefRootVar: string): TJSONObject;
    function Action(const Name, Journal: string): TJSONObject;
    function State(const LabelText: string): TJSONObject;
    procedure AllowGate(const LabelText: string = 'allow');
    procedure EqualJson(Actual: TJSONData; const Expected, Msg: string);
    procedure SameExcept(A, B: TJSONObject; const Excluded: string);
    procedure ValidCommon(S: TJSONObject; const Journal: string; Version: Integer);
    procedure ValidLedger(Row: TJSONArray; ToV, FromV: Integer; const ID, Hash: string);
    procedure ValidPlan(Plan: TJSONObject);
    procedure ValidCommitted(BeforeState, AfterState: TJSONObject; const Journal: string);
    procedure ValidReplayPlan(Replay: TJSONObject);
    function PhysicalSizes(const DbPath: string): TJSONObject;
    function RunCrashChild(const Journal, Phase: string): TJSONObject;
    procedure RunCrashCase(const Journal, Phase: string);
    procedure RunCompatibilityCase(const Journal, Direction, FirstBin, SecondBin,
      RefBin, RefRootVar: string);
    procedure CleanupFixture;
  end;

  TPhysicalOracleTests = class(TPhysicalOracleBase)
  private
    procedure RunCase(const Journal: string);
  published
    procedure DeleteJournal;
    procedure WalJournal;
  end;

  TPhysicalCrashDeleteTests = class(TPhysicalOracleBase)
  published
    procedure BeforeDdl;
    procedure AfterDdl;
    procedure AfterDml;
    procedure AfterValidation;
    procedure AfterLedger;
    procedure AfterVersion;
    procedure BeforeCommit;
    procedure AfterCommit;
  end;

  TPhysicalCrashWalTests = class(TPhysicalOracleBase)
  published
    procedure BeforeDdl;
    procedure AfterDdl;
    procedure AfterDml;
    procedure AfterValidation;
    procedure AfterLedger;
    procedure AfterVersion;
    procedure BeforeCommit;
    procedure AfterCommit;
  end;

  TPhysicalCompatibilityTests = class(TPhysicalOracleBase)
  private
    procedure RunPair(const Journal, Direction: string; RefFirst: Boolean);
  published
    procedure DeleteRefToCand;
    procedure DeleteCandToRef;
    procedure WalRefToCand;
    procedure WalCandToRef;
  end;

  TPhysicalOracleSuite = class(TSynTestsLogged)
  published
    procedure PhysicalDatabase;
  end;

  TPhysicalCrashSuite = class(TSynTestsLogged)
  published
    procedure CrashRecoveryDelete;
    procedure CrashRecoveryWal;
  end;

  TPhysicalCrashDeleteSuite = class(TSynTestsLogged)
  published
    procedure CrashRecoveryDelete;
  end;

  TPhysicalCrashWalSuite = class(TSynTestsLogged)
  published
    procedure CrashRecoveryWal;
  end;

  TPhysicalCompatibilitySuite = class(TSynTestsLogged)
  published
    procedure BidirectionalCompatibility;
  end;

  TPhysicalAllSuite = class(TSynTestsLogged)
  published
    procedure PhysicalDatabase;
    procedure CrashRecoveryDelete;
    procedure CrashRecoveryWal;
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
    Require(S.Size <= 64 * 1024 * 1024, 'Evidence file too large');
    SetLength(Result, S.Size);
    if Result <> '' then
      S.ReadBuffer(Result[1], Length(Result));
  finally
    S.Free;
  end;
end;

function Sha256FileHex(const FileName: string): string;
begin
  Result := string(Sha256(ReadText(FileName)));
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

// JSON object member order is not a semantic contract. Array order and
// scalar types/values remain observable.
function JsonEqual(A, B: TJSONData): Boolean;
var I: Integer; Other: TJSONData;
begin
  if (A=nil) or (B=nil) then
    Exit(A=B);
  if A.JSONType<>B.JSONType then
    Exit(False);
  case A.JSONType of
    jtObject:
      begin
        if A.Count<>B.Count then Exit(False);
        for I:=0 to A.Count-1 do
        begin
          Other:=TJSONObject(B).Find(TJSONObject(A).Names[I]);
          if (Other=nil) or not JsonEqual(A.Items[I],Other) then Exit(False);
        end;
        Result:=True;
      end;
    jtArray:
      begin
        if A.Count<>B.Count then Exit(False);
        for I:=0 to A.Count-1 do
          if not JsonEqual(A.Items[I],B.Items[I]) then Exit(False);
        Result:=True;
      end;
  else
    Result:=A.AsJSON=B.AsJSON;
  end;
end;

function Digits(const S: string): Boolean;
var I: Integer;
begin
  Result := S <> '';
  for I := 1 to Length(S) do
    if not (S[I] in ['0'..'9']) then
      Exit(False);
end;

function UtcStamp(const S: string): Boolean;
begin
  Result := (Length(S) = 24) and (S[5] = '-') and (S[8] = '-') and
    (S[11] = 'T') and (S[14] = ':') and (S[17] = ':') and
    (S[20] = '.') and (S[24] = 'Z') and
    Digits(Copy(S,1,4)+Copy(S,6,2)+Copy(S,9,2)+Copy(S,12,2)+
      Copy(S,15,2)+Copy(S,18,2)+Copy(S,21,3));
end;

procedure EnsureDir700(const Path: string);
var
  Parent: string;
begin
  if DirectoryExists(Path) then
    Exit;
  Parent := ExtractFileDir(ExcludeTrailingPathDelimiter(Path));
  if (Parent <> '') and (Parent <> Path) and not DirectoryExists(Parent) then
    EnsureDir700(Parent);
  Require(fpMkdir(PChar(Path), &700) = 0, 'Cannot create directory: ' + Path);
end;

{ TPhysicalOracleBase }

procedure TPhysicalOracleBase.InitEnv(out Root: string);
begin
  FBinary := GetEnvironmentVariable('MM_ORACLE_BINARY');
  FSelf := ExpandFileName(ParamStr(0));
  Root := GetEnvironmentVariable('MM_ORACLE_EVIDENCE');
  FVersion := GetEnvironmentVariable('MM_EXPECT_SQLITE_VERSION');
  FSourceId := GetEnvironmentVariable('MM_EXPECT_SQLITE_SOURCE_ID');
  Must((FBinary<>'') and (FBinary=ExpandFileName(FBinary)) and FileExists(FBinary)
    and (Root<>'') and (Root=ExpandFileName(Root)) and DirectoryExists(Root)
    and (FVersion<>'') and (FSourceId<>''), 'absolute test environment');
end;

procedure TPhysicalOracleBase.Must(Condition: Boolean; const Msg: string);
begin
  if not Check(Condition, Msg) then
    raise Exception.Create(Msg);
end;

function TPhysicalOracleBase.RunChildWithBinary(const Bin, ExtraEnvVar, ExtraEnvVal: string;
  const Args: array of TRunArg; const LabelText: string; Native: Boolean): RawByteString;
var
  P: TExternalProcess;
  ChildArgs: array of TRunArg;
  Heap, Err: string;
  L: TStringList;
  I, Code, ZeroLines, BaseIdx: Integer;
begin
  Heap := FEvidence + '/' + LabelText + '.heap.log';
  // env(1) replaces inherited names rather than appending duplicates.
  // Arguments remain literal; no shell and no process-global env mutation.
  BaseIdx := 7;
  if ExtraEnvVar <> '' then
    Inc(BaseIdx, 3);
  if Bin <> '' then
    Inc(BaseIdx, 1);
  SetLength(ChildArgs, Length(Args) + BaseIdx);
  ChildArgs[0] := '/usr/bin/env';
  ChildArgs[1] := '-u';
  ChildArgs[2] := 'HEAPTRC';
  ChildArgs[3] := '-u';
  ChildArgs[4] := 'MM_MIGRATION_LAB_ROOT';
  ChildArgs[5] := TRunArg('MM_MIGRATION_LAB_ROOT=' + FFixture);
  ChildArgs[6] := TRunArg('HEAPTRC=log=' + Heap);
  I := 7;
  if ExtraEnvVar <> '' then
  begin
    ChildArgs[I] := '-u';
    ChildArgs[I+1] := TRunArg(ExtraEnvVar);
    ChildArgs[I+2] := TRunArg(ExtraEnvVar + '=' + ExtraEnvVal);
    Inc(I, 3);
  end;
  if Bin <> '' then
  begin
    ChildArgs[I] := TRunArg(Bin);
    Inc(I);
  end;
  for Code := 0 to High(Args) do
    ChildArgs[I + Code] := Args[Code];
  P := TExternalProcess.Create;
  try
    Must(P.Start(ChildArgs, '', FFixture, RUN_PROCESS - [roStderrMerge] +
      [roStderrPipe, roCloseChildren]), LabelText + ': start');
    // Capture diagnostics even if the child returns an error.
    Code := P.WaitFor(60000);
    if P.Running then
    begin
      P.Kill;
      P.WaitFor(5000);
    end;
    Require(P.CallbackFailures = [], LabelText + ': TExternalProcess callback failure');
    Result := P.ReadAvailable;
    Err := string(P.ReadErrorAvailable);
    SaveText(FEvidence + '/' + LabelText + '.log', Result);
    SaveText(FEvidence + '/' + LabelText + '.stderr.log', RawByteString(Err));
    Must(Code = 0, LabelText + ': exit');
    Must(P.ExitCode = 0, LabelText + ': stored exit');
    Must(Err = '', LabelText + ': unexpected stderr');
  finally
    P.Free;
  end;
  if Native then
  begin
    L := TStringList.Create;
    try
      L.Text := string(ReadText(Heap));
      ZeroLines := 0;
      for I := 0 to L.Count - 1 do
        if Trim(L[I]) = '0 unfreed memory blocks : 0' then
          Inc(ZeroLines);
      Must(ZeroLines = 1, LabelText + ': HeapTrc zero');
    finally
      L.Free;
    end;
  end;
end;

function TPhysicalOracleBase.RunChild(const Args: array of TRunArg;
  const LabelText: string; Native: Boolean): RawByteString;
begin
  Result := RunChildWithBinary('', '', '', Args, LabelText, Native);
end;

function TPhysicalOracleBase.ActionFor(const Bin, Name, Journal, LabelPrefix,
  RefRootVar: string): TJSONObject;
var L: TStringList; I, Plans, Passes, Versions, Sources, Journals, Failures: Integer;
    S, PlanText, ExtraVar, ExtraVal, Lbl: string;
begin
  Result := nil;
  ExtraVar := '';
  ExtraVal := '';
  if (RefRootVar <> '') and (RefRootVar <> 'MM_MIGRATION_LAB_ROOT') then
  begin
    ExtraVar := RefRootVar;
    ExtraVal := FFixture;
  end;
  if LabelPrefix <> '' then
    Lbl := LabelPrefix + '-' + Name
  else
    Lbl := Name;
  L := TStringList.Create;
  try
    L.Text := string(RunChildWithBinary(Bin, ExtraVar, ExtraVal,
      ['--migration-manager-lab', TRunArg(Name), TRunArg(Journal)], Lbl, True));
    Plans := 0; Passes := 0; Versions := 0; Sources := 0; Journals := 0; Failures := 0;
    for I := 0 to L.Count-1 do
    begin
      S := L[I];
      if S = 'LAB_ACTION_PASS=' + Name then Inc(Passes);
      if S = 'SQLITE_VERSION=' + FVersion then Inc(Versions);
      if S = 'SQLITE_SOURCE_ID=' + FSourceId then Inc(Sources);
      if S = 'JOURNAL=' + Journal then Inc(Journals);
      if S = 'EXPECTED_FAILURE=Migration postcondition failed' then Inc(Failures);
      if Pos('PLAN=', S) = 1 then
      begin
        Inc(Plans);
        PlanText := Copy(S, 6, MaxInt);
      end;
    end;
    Must((Passes=1) and (Versions=1) and (Sources=1) and (Journals=1),
      Name + ': exact fixture markers');
    Must(Failures = Ord(Name='fail'), Name + ': expected failure marker');
    Must(Plans = Ord(Name<>'init'), Name + ': plan count');
    if Plans=1 then
      Result := ParseObject(RawByteString(PlanText));
  finally
    L.Free;
  end;
end;

function TPhysicalOracleBase.Action(const Name, Journal: string): TJSONObject;
begin
  Result := ActionFor(FBinary, Name, Journal, '', '');
end;

function TPhysicalOracleBase.State(const LabelText: string): TJSONObject;
var R, Ref: TJSONObject; Python, Script: string;
begin
  R := ParseObject(RunChild([TRunArg(FSelf), '--snapshot',
    TRunArg(FFixture+'/fixture.sqlite3')], LabelText+'.snapshot'));
  try
    SaveText(FEvidence+'/'+LabelText+'.json', RawByteString(R.AsJSON+#10));
    Python := GetEnvironmentVariable('MM_ORACLE_PYTHON');
    if Python <> '' then
    begin
      Script := GetEnvironmentVariable('MM_ORACLE_PYTHON_SCRIPT');
      Must(Script <> '', 'Python reference script configured');
      Ref := ParseObject(RunChild([TRunArg(Python), TRunArg(Script), '--snapshot',
        TRunArg(FFixture+'/fixture.sqlite3')], LabelText+'.python', False));
      try
        Must(JsonEqual(Ref,R), LabelText + ': independent Python snapshot parity');
      finally
        Ref.Free;
      end;
    end;
    Result := R;
  except
    R.Free;
    raise;
  end;
end;

procedure TPhysicalOracleBase.AllowGate(const LabelText: string);
var
  OutText: string;
begin
  OutText := string(RunChild([TRunArg(FSelf), '--allow',
    TRunArg(FFixture+'/fixture.sqlite3')], LabelText));
  Must(Trim(OutText) = 'ORACLE_ALLOW=PASS', 'independent gate mutation');
end;

procedure TPhysicalOracleBase.EqualJson(Actual: TJSONData; const Expected, Msg: string);
var E: TJSONData;
begin
  E := GetJSON(Expected);
  try
    Must(JsonEqual(Actual,E), Msg);
  finally
    E.Free;
  end;
end;

procedure TPhysicalOracleBase.SameExcept(A, B: TJSONObject; const Excluded: string);
var I: Integer; N: string;
begin
  Must(A.Count = B.Count, 'snapshot field count');
  for I := 0 to A.Count-1 do
  begin
    N := A.Names[I];
    if N <> Excluded then
      Must(JsonEqual(A.Items[I],Field(B,N)), 'unchanged field: ' + N);
  end;
end;

procedure TPhysicalOracleBase.ValidCommon(S: TJSONObject; const Journal: string; Version: Integer);
var Rows, Row: TJSONArray; I, Objects, Matching: Integer;
begin
  EqualJson(Field(S,'application_id'), '1234567', 'application id');
  EqualJson(Field(S,'user_version'), IntToStr(Version), 'schema version');
  EqualJson(Field(S,'journal'), '"'+Journal+'"', 'journal mode');
  EqualJson(Field(S,'integrity'), '[["ok"]]', 'integrity check');
  EqualJson(Field(S,'foreign_keys'), '[]', 'foreign key check');
  EqualJson(Field(S,'child'), '[[1,2]]', 'child data');
  EqualJson(Field(S,'child_fk_definition'),
    '[[0,0,"Item","ItemID","ID","NO ACTION","NO ACTION","NONE"]]', 'FK definition');
  Rows := AsArray(Field(S,'schema'));
  Objects := 0;
  Matching := 0;
  for I:=0 to Rows.Count-1 do
  begin
    Row := AsArray(Rows.Items[I]);
    if Row.Items[2].AsString='SchemaMigration' then
    begin
      Inc(Objects);
      if (Row.Items[0].AsString='table') and
         (Row.Items[1].AsString='SchemaMigration') and
         (Row.Items[4].AsString=LEDGER_DDL) then
        Inc(Matching);
    end;
  end;
  Must((Objects=2) and (Matching=1), 'exact ledger schema and objects');
end;

procedure TPhysicalOracleBase.ValidLedger(Row: TJSONArray; ToV, FromV: Integer;
  const ID, Hash: string);
begin
  Must(Row.Count = 7, 'ledger width');
  EqualJson(Row.Items[0], IntToStr(ToV), 'ledger to');
  EqualJson(Row.Items[1], IntToStr(FromV), 'ledger from');
  EqualJson(Row.Items[2], '"'+ID+'"', 'ledger id');
  Must((Row.Items[3].JSONType=jtString) and
    SameText(Row.Items[3].AsString,Hash), 'independent fixed definition hash');
  Must((Row.Items[4].JSONType=jtString) and UtcStamp(Row.Items[4].AsString), 'ledger UTC');
  Must((Row.Items[5].JSONType=jtNumber) and Digits(Row.Items[5].AsJSON), 'ledger duration');
  EqualJson(Row.Items[6], '"migration-lab"', 'ledger build id');
end;

procedure TPhysicalOracleBase.ValidPlan(Plan: TJSONObject);
var Steps: TJSONArray; Step: TJSONObject;
begin
  EqualJson(Field(Plan,'family'), '"migration-lab"', 'plan family');
  EqualJson(Field(Plan,'currentVersion'), '1', 'plan current');
  EqualJson(Field(Plan,'targetVersion'), '2', 'plan target');
  EqualJson(Field(Plan,'pending'), '1', 'plan pending');
  EqualJson(Field(Plan,'hasHistory'), 'true', 'plan history');
  Steps := AsArray(Field(Plan,'migrations'));
  Must(Steps.Count=1, 'plan step count');
  Step := AsObject(Steps.Items[0]);
  EqualJson(Field(Step,'id'), '"add-score"', 'plan id');
  EqualJson(Field(Step,'from'), '1', 'plan from');
  EqualJson(Field(Step,'to'), '2', 'plan to');
  Must((Field(Step,'sha256').JSONType=jtString) and
    SameText(Field(Step,'sha256').AsString, STEP_HASH), 'plan hash');
end;

procedure TPhysicalOracleBase.ValidReplayPlan(Replay: TJSONObject);
begin
  EqualJson(Field(Replay,'family'),'"migration-lab"','replay family');
  EqualJson(Field(Replay,'targetVersion'),'2','replay target');
  EqualJson(Field(Replay,'currentVersion'),'2','replay current');
  EqualJson(Field(Replay,'pending'),'0','replay pending');
  EqualJson(Field(Replay,'migrations'),'[]','replay steps');
  EqualJson(Field(Replay,'hasHistory'),'true','replay history');
end;

function OtherSchema(S: TJSONObject; out ItemCount: Integer): TJSONArray;
var Rows, Row: TJSONArray; I: Integer;
begin
  Rows := AsArray(Field(S,'schema'));
  ItemCount := 0;
  Result := TJSONArray.Create;
  try
    for I := 0 to Rows.Count-1 do
    begin
      Row := AsArray(Rows.Items[I]);
      Require(Row.Count=5, 'Invalid sqlite_schema row');
      if Row.Items[1].AsString='Item' then
      begin
        Inc(ItemCount);
        Require(Row.Items[0].AsString='table','Item is not a table');
      end
      else
        Result.Add(Row.Clone);
    end;
  except
    Result.Free;
    raise;
  end;
end;

procedure TPhysicalOracleBase.ValidCommitted(BeforeState, AfterState: TJSONObject;
  const Journal: string);
var ExpectedColumns: TJSONObject; BeforeOther, AfterOther, Ledger, Rows, Row: TJSONArray;
    N1, N2, I: Integer; Found: Boolean;
begin
  ValidCommon(AfterState,Journal,2);
  EqualJson(Field(AfterState,'item'), '[[1,"changed",7],[2,"changed",14],[3,"changed",21]]', 'committed data');
  EqualJson(Field(AfterState,'gate'), '[[1,1]]', 'committed gate');
  ExpectedColumns := AsObject(Field(BeforeState,'columns').Clone);
  try
    AsArray(Field(ExpectedColumns,'Item')).Add(GetJSON('[2,"Score","INTEGER",1,"0",0]'));
    Must(JsonEqual(Field(AfterState,'columns'),ExpectedColumns), 'exact committed columns');
  finally
    ExpectedColumns.Free;
  end;
  BeforeOther := OtherSchema(BeforeState,N1);
  try
    AfterOther := OtherSchema(AfterState,N2);
    try
      Must((N1=1) and (N2=1) and (JsonEqual(BeforeOther,AfterOther)), 'other schema unchanged');
    finally
      AfterOther.Free;
    end;
  finally
    BeforeOther.Free;
  end;
  Rows := AsArray(Field(AfterState,'schema'));
  Found := False;
  for I := 0 to Rows.Count-1 do
  begin
    Row := AsArray(Rows.Items[I]);
    if Row.Items[1].AsString='Item' then
      Found := Pos('Score INTEGER NOT NULL DEFAULT 0', Row.Items[4].AsString)>0;
  end;
  Must(Found, 'committed DDL');
  Ledger := AsArray(Field(AfterState,'ledger'));
  Must(Ledger.Count=2, 'committed ledger count');
  Must(JsonEqual(Ledger.Items[0],AsArray(Field(BeforeState,'ledger')).Items[0]), 'baseline unchanged');
  ValidLedger(AsArray(Ledger.Items[1]),2,1,'add-score',STEP_HASH);
end;

function TPhysicalOracleBase.PhysicalSizes(const DbPath: string): TJSONObject;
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

function TPhysicalOracleBase.RunCrashChild(const Journal, Phase: string): TJSONObject;
var
  P: TExternalProcess;
  ChildArgs: array of TRunArg;
  ExpectedMarker, Heap, Line, PlanText: string;
  Transcript, Chunk, ErrBuf: RawByteString;
  StartedUs, MarkerUs, KillStartUs, KillUs, NowUs, DeadlineUs: Int64;
  Marked: Boolean;
  Code, I, MarkerCount, Versions, Sources, Journals, Plans, LabActions: Integer;
  LastNL: SizeInt;
  Lines: TStringList;
  SizesAtMarker, PlanObj: TJSONObject;
begin
  ExpectedMarker := 'CRASH_READY=' + Phase + ':' + IntToStr(Ord(Phase <> 'after-commit'));
  Heap := FEvidence + '/crash.heap.log';
  SetLength(ChildArgs, 14);
  ChildArgs[0] := '/usr/bin/env';
  ChildArgs[1] := '-u';
  ChildArgs[2] := 'HEAPTRC';
  ChildArgs[3] := '-u';
  ChildArgs[4] := 'MM_MIGRATION_LAB_ROOT';
  ChildArgs[5] := '-u';
  ChildArgs[6] := 'MM_MIGRATION_LAB_PHASE';
  ChildArgs[7] := TRunArg('MM_MIGRATION_LAB_ROOT=' + FFixture);
  ChildArgs[8] := TRunArg('MM_MIGRATION_LAB_PHASE=' + Phase);
  ChildArgs[9] := TRunArg('HEAPTRC=log=' + Heap);
  ChildArgs[10] := TRunArg(FBinary);
  ChildArgs[11] := '--migration-manager-lab';
  ChildArgs[12] := 'crash';
  ChildArgs[13] := TRunArg(Journal);

  Transcript := '';
  ErrBuf := '';
  Marked := False;
  SizesAtMarker := nil;
  PlanObj := nil;
  Code := -1;
  MarkerUs := 0;
  KillUs := 0;
  QueryPerformanceMicroSeconds(StartedUs);
  DeadlineUs := StartedUs + 30000000;

  P := TExternalProcess.Create;
  try
    Must(P.Start(ChildArgs, '', FFixture, RUN_PROCESS - [roStderrMerge] +
      [roStdinPipe, roStderrPipe, roCloseChildren]), Phase + ': crash start');
    try
      // stdin remains open without bytes; child blocks in ReadLn after marker.
      while not Marked do
      begin
        Chunk := P.ReadAvailable;
        if Chunk <> '' then
        begin
          Transcript := Transcript + Chunk;
          Require(Length(Transcript) <= 1024 * 1024, Phase + ': crash transcript too large');
          LastNL := Length(Transcript);
          while (LastNL > 0) and (Transcript[LastNL] <> #10) do
            Dec(LastNL);
          if LastNL > 0 then
          begin
            Lines := TStringList.Create;
            try
              Lines.Text := string(Copy(Transcript, 1, LastNL));
              for I := 0 to Lines.Count - 1 do
              begin
                Line := TrimRight(Lines[I]);
                if Pos('CRASH_READY=', Line) = 1 then
                begin
                  Must(Line = ExpectedMarker, Phase + ': unexpected crash marker ' + Line);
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
          begin
            Chunk := P.ReadAvailable;
            Transcript := Transcript + Chunk;
            Must(False, Phase + ': child exited before crash marker');
          end;
          QueryPerformanceMicroSeconds(NowUs);
          Require(NowUs < DeadlineUs, Phase + ': crash marker timeout');
          SleepHiRes(1);
        end;
      end;

      QueryPerformanceMicroSeconds(NowUs);
      MarkerUs := NowUs - StartedUs;
      SizesAtMarker := PhysicalSizes(FFixture + '/fixture.sqlite3');
      Must(P.Running, Phase + ': child not alive at marker');
      QueryPerformanceMicroSeconds(KillStartUs);
      P.Kill;
      Code := P.WaitFor(10000);
      QueryPerformanceMicroSeconds(NowUs);
      KillUs := NowUs - KillStartUs;
      Require(P.CallbackFailures = [], Phase + ': callback failure');
      Must((Code = -SIGKILL) and (P.ExitCode = -SIGKILL), Phase + ': not a SIGKILL exit');
    finally
      // Always kill and reap before any oracle opens the DB, even on failure.
      if P.Running then
      begin
        P.Kill;
        P.WaitFor(10000);
      end;
      Transcript := Transcript + P.ReadAvailable;
      ErrBuf := P.ReadErrorAvailable;
      SaveText(FEvidence + '/crash.log', Transcript);
      SaveText(FEvidence + '/crash.stderr.log', ErrBuf);
    end;
  finally
    P.Free;
  end;

  Lines := TStringList.Create;
  try
    Lines.Text := string(Transcript);
    MarkerCount := 0; Versions := 0; Sources := 0; Journals := 0; Plans := 0; LabActions := 0;
    PlanText := '';
    for I := 0 to Lines.Count - 1 do
    begin
      Line := TrimRight(Lines[I]);
      if Line = ExpectedMarker then Inc(MarkerCount);
      if Line = 'SQLITE_VERSION=' + FVersion then Inc(Versions);
      if Line = 'SQLITE_SOURCE_ID=' + FSourceId then Inc(Sources);
      if Line = 'JOURNAL=' + Journal then Inc(Journals);
      if Pos('LAB_ACTION_', Line) = 1 then Inc(LabActions);
      if Pos('PLAN=', Line) = 1 then
      begin
        Inc(Plans);
        PlanText := Copy(Line, 6, MaxInt);
      end;
    end;
    Must(MarkerCount = 1, Phase + ': exact crash marker count');
    Must((Versions = 1) and (Sources = 1) and (Journals = 1), Phase + ': crash runtime markers');
    Must(LabActions = 0, Phase + ': crash child completed unexpectedly');
    Must(Plans = 1, Phase + ': crash plan count');
    PlanObj := ParseObject(RawByteString(PlanText));
    ValidPlan(PlanObj);
  finally
    Lines.Free;
  end;

  Result := TJSONObject.Create;
  try
    Result.Add('phase', Phase);
    Result.Add('journal', Journal);
    Result.Add('returncode', Code);
    Result.Add('marker', ExpectedMarker);
    Result.Add('marker_seconds', MarkerUs / 1e6);
    Result.Add('kill_seconds', KillUs / 1e6);
    Result.Add('sizes_at_marker', SizesAtMarker);
    SizesAtMarker := nil;
    Result.Add('sizes_after_kill', PhysicalSizes(FFixture + '/fixture.sqlite3'));
    Result.Add('plan', PlanObj);
    PlanObj := nil;
  except
    SizesAtMarker.Free;
    PlanObj.Free;
    Result.Free;
    raise;
  end;
end;

procedure TPhysicalOracleBase.CleanupFixture;
const
  Suffixes: array[0..3] of string = ('', '-wal', '-shm', '-journal');
var
  I: Integer;
begin
  if FFixture = '' then
    Exit;
  for I := 0 to 3 do
    if FileExists(FFixture + '/fixture.sqlite3' + Suffixes[I]) then
      Require(DeleteFile(FFixture + '/fixture.sqlite3' + Suffixes[I]), 'Fixture cleanup failed');
  if FileExists(FFixture + '/lab.owner') then
    Require(DeleteFile(FFixture + '/lab.owner'), 'Fixture marker cleanup failed');
  if DirectoryExists(FFixture) then
    Require(RemoveDir(FFixture), 'Fixture directory cleanup failed');
  FFixture := '';
end;

procedure TPhysicalOracleBase.RunCrashCase(const Journal, Phase: string);
var
  G: TGUID;
  Root: string;
  SeededState, BeforeState, RecoveredState, AfterRetryState, ReplayedState,
    CrashRes, RetryPlan, ReplayPlan, ExpectedAfter, InitPlan: TJSONObject;
  Ledger, Cols: TJSONArray;
  RecStartUs, RecEndUs: Int64;
begin
  InitEnv(Root);
  FEvidence := Root + '/crash/' + Journal + '/' + Phase;
  EnsureDir700(FEvidence);
  Must(CreateGUID(G) = 0, 'fixture GUID');
  FFixture := FEvidence + '/lab-migration-01-' + GUIDToString(G);
  Must(fpMkdir(PChar(FFixture), &700) = 0, 'new private fixture');
  SeededState := nil; BeforeState := nil; RecoveredState := nil;
  AfterRetryState := nil; ReplayedState := nil; CrashRes := nil;
  RetryPlan := nil; ReplayPlan := nil; InitPlan := nil;
  try
    SaveText(FFixture + '/lab.owner', 'LAB-MIGRATION-01'#10);
    InitPlan := Action('init', Journal);
    FreeAndNil(InitPlan);
    SeededState := State('01-seeded');
    ValidCommon(SeededState, Journal, 1);
    EqualJson(Field(SeededState, 'item'), '[[1,"one"],[2,"two"],[3,"three"]]', 'seed data');
    EqualJson(Field(SeededState, 'gate'), '[[1,0]]', 'initial gate');
    Ledger := AsArray(Field(SeededState, 'ledger'));
    Must(Ledger.Count = 1, 'baseline ledger count');
    ValidLedger(AsArray(Ledger.Items[0]), 1, 1, 'baseline-migration-lab-1', BASE_HASH);
    Cols := AsArray(Field(AsObject(Field(SeededState, 'columns')), 'Item'));
    Must(Cols.Count = 2, 'baseline column count');
    EqualJson(Cols, '[[0,"ID","INTEGER",0,null,1],[1,"Name","TEXT",1,null,0]]',
      'exact baseline Item columns');

    AllowGate;
    BeforeState := State('02-before-crash');
    SameExcept(SeededState, BeforeState, 'gate');
    EqualJson(Field(BeforeState, 'gate'), '[[1,1]]', 'allowed gate');

    CrashRes := RunCrashChild(Journal, Phase);
    SaveText(FEvidence + '/crash-result.json', RawByteString(CrashRes.FormatJSON + #10));

    // First DB open after kill: independent oracle; never retry beforehand.
    QueryPerformanceMicroSeconds(RecStartUs);
    RecoveredState := State('03-recovered');
    QueryPerformanceMicroSeconds(RecEndUs);
    CrashRes.Add('oracle_seconds', (RecEndUs - RecStartUs) / 1e6);
    CrashRes.Add('sizes_after_oracle', PhysicalSizes(FFixture + '/fixture.sqlite3'));

    if Phase = 'after-commit' then
    begin
      ValidCommitted(BeforeState, RecoveredState, Journal);
      ExpectedAfter := RecoveredState;
    end
    else
    begin
      SameExcept(BeforeState, RecoveredState, '');
      RetryPlan := Action('apply', Journal);
      ValidPlan(RetryPlan);
      Must(JsonEqual(RetryPlan, Field(CrashRes, 'plan')), 'retry plan/checksum unchanged');
      AfterRetryState := State('04-after-retry');
      ValidCommitted(BeforeState, AfterRetryState, Journal);
      ExpectedAfter := AfterRetryState;
    end;

    ReplayPlan := Action('replay', Journal);
    ValidReplayPlan(ReplayPlan);
    ReplayedState := State('05-after-replay');
    SameExcept(ExpectedAfter, ReplayedState, '');

    CrashRes.Add('recovered_version', Field(RecoveredState, 'user_version').AsInteger);
    CrashRes.Add('verified', True);
    SaveText(FEvidence + '/crash-result.json', RawByteString(CrashRes.FormatJSON + #10));
    WriteLn;
    WriteLn('MM_NATIVE_CRASH_CASE journal=', Journal, ' phase=', Phase, ' result=PASS');
  finally
    ReplayPlan.Free; RetryPlan.Free; CrashRes.Free;
    ReplayedState.Free; AfterRetryState.Free; RecoveredState.Free;
    BeforeState.Free; SeededState.Free; InitPlan.Free;
    CleanupFixture;
  end;
end;

procedure TPhysicalOracleBase.RunCompatibilityCase(const Journal, Direction,
  FirstBin, SecondBin, RefBin, RefRootVar: string);
var
  G: TGUID;
  Root, FirstVar, SecondVar: string;
  BeforeState, FailedState, AllowedState, CommittedState, ReplayedState,
    InitPlan, FailedPlan, AppliedPlan, ReplayPlan: TJSONObject;
  Ledger: TJSONArray;
begin
  InitEnv(Root);
  Must((FirstBin <> '') and FileExists(FirstBin) and
       (SecondBin <> '') and FileExists(SecondBin) and
       (ExpandFileName(FirstBin) <> ExpandFileName(SecondBin)),
       'distinct candidate and reference binaries');
  FEvidence := Root + '/compat-' + Journal + '-' + Direction;
  EnsureDir700(FEvidence);
  Must(CreateGUID(G) = 0, 'fixture GUID');
  FFixture := FEvidence + '/lab-migration-01-' + GUIDToString(G);
  Must(fpMkdir(PChar(FFixture), &700) = 0, 'new private fixture');

  if ExpandFileName(FirstBin) = ExpandFileName(RefBin) then
    FirstVar := RefRootVar
  else
    FirstVar := '';
  if ExpandFileName(SecondBin) = ExpandFileName(RefBin) then
    SecondVar := RefRootVar
  else
    SecondVar := '';

  BeforeState := nil; FailedState := nil; AllowedState := nil;
  CommittedState := nil; ReplayedState := nil;
  InitPlan := nil; FailedPlan := nil; AppliedPlan := nil; ReplayPlan := nil;
  try
    SaveText(FFixture + '/lab.owner', 'LAB-MIGRATION-01'#10);
    InitPlan := ActionFor(FirstBin, 'init', Journal, 'first', FirstVar);
    FreeAndNil(InitPlan);
    BeforeState := State('01-baseline');
    ValidCommon(BeforeState, Journal, 1);
    Ledger := AsArray(Field(BeforeState, 'ledger'));
    Must(Ledger.Count = 1, 'baseline count');
    ValidLedger(AsArray(Ledger.Items[0]), 1, 1, 'baseline-migration-lab-1', BASE_HASH);

    FailedPlan := ActionFor(SecondBin, 'fail', Journal, 'second', SecondVar);
    ValidPlan(FailedPlan);
    FailedState := State('02-failure');
    SameExcept(BeforeState, FailedState, '');

    AllowGate;
    AllowedState := State('03-allowed');
    SameExcept(BeforeState, AllowedState, 'gate');
    EqualJson(Field(AllowedState, 'gate'), '[[1,1]]', 'allowed gate');

    AppliedPlan := ActionFor(SecondBin, 'apply', Journal, 'second', SecondVar);
    ValidPlan(AppliedPlan);
    Must(JsonEqual(AppliedPlan, FailedPlan), 'definition unchanged across engines');
    CommittedState := State('04-committed');
    ValidCommitted(BeforeState, CommittedState, Journal);

    ReplayPlan := ActionFor(FirstBin, 'replay', Journal, 'first', FirstVar);
    ValidReplayPlan(ReplayPlan);
    ReplayedState := State('05-replay');
    SameExcept(CommittedState, ReplayedState, '');
    WriteLn;
    WriteLn('MM_NATIVE_COMPAT_CASE journal=', Journal, ' direction=', Direction, ' result=PASS');
  finally
    ReplayPlan.Free; AppliedPlan.Free; FailedPlan.Free; InitPlan.Free;
    ReplayedState.Free; CommittedState.Free; AllowedState.Free;
    FailedState.Free; BeforeState.Free;
    CleanupFixture;
  end;
end;

{ TPhysicalOracleTests — MM-05 exact baseline }

procedure TPhysicalOracleTests.RunCase(const Journal: string);
var
  G: TGUID;
  BeforeState, FailedState, AllowedState, AfterState, ReplayedState,
    FailedPlan, AppliedPlan, Replay: TJSONObject;
  Ledger, Cols: TJSONArray;
  Root: string;
begin
  InitEnv(Root);
  FEvidence := Root+'/'+Journal;
  Must(fpMkdir(PChar(FEvidence),&700)=0, 'new evidence directory');
  Must(CreateGUID(G)=0, 'fixture GUID');
  FFixture := FEvidence+'/lab-migration-01-'+GUIDToString(G);
  Must(fpMkdir(PChar(FFixture),&700)=0, 'new private fixture');
  BeforeState:=nil; FailedState:=nil; AllowedState:=nil; AfterState:=nil;
  ReplayedState:=nil; FailedPlan:=nil; AppliedPlan:=nil; Replay:=nil;
  try
    SaveText(FFixture+'/lab.owner','LAB-MIGRATION-01'#10);
    // init is required to return no plan.
    FailedPlan := Action('init',Journal);
    FreeAndNil(FailedPlan);
    BeforeState := State('01-before');
    ValidCommon(BeforeState,Journal,1);
    EqualJson(Field(BeforeState,'item'),'[[1,"one"],[2,"two"],[3,"three"]]','seed data');
    EqualJson(Field(BeforeState,'gate'),'[[1,0]]','initial gate');
    Ledger := AsArray(Field(BeforeState,'ledger'));
    Must(Ledger.Count=1,'baseline ledger count');
    ValidLedger(AsArray(Ledger.Items[0]),1,1,'baseline-migration-lab-1',BASE_HASH);
    Cols := AsArray(Field(AsObject(Field(BeforeState,'columns')),'Item'));
    Must(Cols.Count=2,'baseline column count');
    EqualJson(AsArray(Cols.Items[0]).Items[1],'"ID"','baseline ID column');
    EqualJson(AsArray(Cols.Items[1]).Items[1],'"Name"','baseline Name column');
    EqualJson(Cols,'[[0,"ID","INTEGER",0,null,1],[1,"Name","TEXT",1,null,0]]',
      'exact baseline Item columns');
    FailedPlan := Action('fail',Journal);
    ValidPlan(FailedPlan);
    FailedState := State('02-after-failure');
    SameExcept(BeforeState,FailedState,'');
    AllowGate;
    AllowedState := State('03-allowed');
    SameExcept(BeforeState,AllowedState,'gate');
    EqualJson(Field(AllowedState,'gate'),'[[1,1]]','allowed gate');
    AppliedPlan := Action('apply',Journal);
    ValidPlan(AppliedPlan);
    Must(JsonEqual(AppliedPlan,FailedPlan),'same retry plan');
    AfterState := State('04-after-commit');
    ValidCommitted(BeforeState,AfterState,Journal);
    Replay := Action('replay',Journal);
    ValidReplayPlan(Replay);
    ReplayedState := State('05-after-replay');
    SameExcept(AfterState,ReplayedState,'');
    WriteLn;
    WriteLn('MM_NATIVE_ORACLE_CASE journal=',Journal,' snapshots=5 result=PASS');
  finally
    Replay.Free; AppliedPlan.Free; FailedPlan.Free; ReplayedState.Free;
    AfterState.Free; AllowedState.Free; FailedState.Free; BeforeState.Free;
    CleanupFixture;
  end;
end;

procedure TPhysicalOracleTests.DeleteJournal;
begin
  RunCase('delete');
end;

procedure TPhysicalOracleTests.WalJournal;
begin
  RunCase('wal');
end;

{ TPhysicalCrashDeleteTests }

procedure TPhysicalCrashDeleteTests.BeforeDdl;
begin
  RunCrashCase('delete', 'before-ddl');
end;

procedure TPhysicalCrashDeleteTests.AfterDdl;
begin
  RunCrashCase('delete', 'after-ddl');
end;

procedure TPhysicalCrashDeleteTests.AfterDml;
begin
  RunCrashCase('delete', 'after-dml');
end;

procedure TPhysicalCrashDeleteTests.AfterValidation;
begin
  RunCrashCase('delete', 'after-validation');
end;

procedure TPhysicalCrashDeleteTests.AfterLedger;
begin
  RunCrashCase('delete', 'after-ledger');
end;

procedure TPhysicalCrashDeleteTests.AfterVersion;
begin
  RunCrashCase('delete', 'after-version');
end;

procedure TPhysicalCrashDeleteTests.BeforeCommit;
begin
  RunCrashCase('delete', 'before-commit');
end;

procedure TPhysicalCrashDeleteTests.AfterCommit;
begin
  RunCrashCase('delete', 'after-commit');
end;

{ TPhysicalCrashWalTests }

procedure TPhysicalCrashWalTests.BeforeDdl;
begin
  RunCrashCase('wal', 'before-ddl');
end;

procedure TPhysicalCrashWalTests.AfterDdl;
begin
  RunCrashCase('wal', 'after-ddl');
end;

procedure TPhysicalCrashWalTests.AfterDml;
begin
  RunCrashCase('wal', 'after-dml');
end;

procedure TPhysicalCrashWalTests.AfterValidation;
begin
  RunCrashCase('wal', 'after-validation');
end;

procedure TPhysicalCrashWalTests.AfterLedger;
begin
  RunCrashCase('wal', 'after-ledger');
end;

procedure TPhysicalCrashWalTests.AfterVersion;
begin
  RunCrashCase('wal', 'after-version');
end;

procedure TPhysicalCrashWalTests.BeforeCommit;
begin
  RunCrashCase('wal', 'before-commit');
end;

procedure TPhysicalCrashWalTests.AfterCommit;
begin
  RunCrashCase('wal', 'after-commit');
end;

{ TPhysicalCompatibilityTests }

procedure TPhysicalCompatibilityTests.RunPair(const Journal, Direction: string; RefFirst: Boolean);
var
  Cand, Ref, RefVar: string;
begin
  Cand := GetEnvironmentVariable('MM_ORACLE_BINARY');
  Ref := GetEnvironmentVariable('MM_REFERENCE_BIN');
  RefVar := GetEnvironmentVariable('MM_REFERENCE_ROOT_VAR');
  if RefVar = '' then
    RefVar := 'MM_MIGRATION_LAB_ROOT';
  if RefFirst then
    RunCompatibilityCase(Journal, Direction, Ref, Cand, Ref, RefVar)
  else
    RunCompatibilityCase(Journal, Direction, Cand, Ref, Ref, RefVar);
end;

procedure TPhysicalCompatibilityTests.DeleteRefToCand;
begin
  RunPair('delete', 'reference-to-candidate', True);
end;

procedure TPhysicalCompatibilityTests.DeleteCandToRef;
begin
  RunPair('delete', 'candidate-to-reference', False);
end;

procedure TPhysicalCompatibilityTests.WalRefToCand;
begin
  RunPair('wal', 'reference-to-candidate', True);
end;

procedure TPhysicalCompatibilityTests.WalCandToRef;
begin
  RunPair('wal', 'candidate-to-reference', False);
end;

{ Suites }

procedure TPhysicalOracleSuite.PhysicalDatabase;
begin
  AddCase(TPhysicalOracleTests);
end;

procedure TPhysicalCrashSuite.CrashRecoveryDelete;
begin
  AddCase(TPhysicalCrashDeleteTests);
end;

procedure TPhysicalCrashSuite.CrashRecoveryWal;
begin
  AddCase(TPhysicalCrashWalTests);
end;

procedure TPhysicalCrashDeleteSuite.CrashRecoveryDelete;
begin
  AddCase(TPhysicalCrashDeleteTests);
end;

procedure TPhysicalCrashWalSuite.CrashRecoveryWal;
begin
  AddCase(TPhysicalCrashWalTests);
end;

procedure TPhysicalCompatibilitySuite.BidirectionalCompatibility;
begin
  AddCase(TPhysicalCompatibilityTests);
end;

procedure TPhysicalAllSuite.PhysicalDatabase;
begin
  AddCase(TPhysicalOracleTests);
end;

procedure TPhysicalAllSuite.CrashRecoveryDelete;
begin
  AddCase(TPhysicalCrashDeleteTests);
end;

procedure TPhysicalAllSuite.CrashRecoveryWal;
begin
  AddCase(TPhysicalCrashWalTests);
end;

procedure WriteCrashSummary(const Root: string; IncludeDelete, IncludeWal: Boolean);
var
  Arr: TJSONArray;
  J, P: Integer;
  Journal, Path: string;
begin
  Arr := TJSONArray.Create;
  try
    for J := 0 to 1 do
    begin
      if (J = 0) and not IncludeDelete then Continue;
      if (J = 1) and not IncludeWal then Continue;
      if J = 0 then Journal := 'delete' else Journal := 'wal';
      for P := Low(CRASH_PHASES) to High(CRASH_PHASES) do
      begin
        Path := Root + '/crash/' + Journal + '/' + CRASH_PHASES[P] + '/crash-result.json';
        if FileExists(Path) then
          Arr.Add(ParseObject(ReadText(Path)));
      end;
    end;
    SaveText(Root + '/crash-summary.json', RawByteString(Arr.FormatJSON + #10));
  finally
    Arr.Free;
  end;
end;

procedure WriteCompatibilitySummary(const Root, Cand, Ref, SourceId: string);
var
  Obj, Item: TJSONObject;
  Cases: TJSONArray;
  J, D: Integer;
  Journal, Dir: string;
begin
  Obj := TJSONObject.Create;
  try
    Obj.Add('candidate_sha256', Sha256FileHex(Cand));
    Obj.Add('reference_sha256', Sha256FileHex(Ref));
    Obj.Add('sqlite_source_id', SourceId);
    Cases := TJSONArray.Create;
    Obj.Add('cases', Cases);
    for J := 0 to 1 do
    begin
      if J = 0 then Journal := 'delete' else Journal := 'wal';
      for D := 0 to 1 do
      begin
        if D = 0 then Dir := 'reference-to-candidate' else Dir := 'candidate-to-reference';
        Item := TJSONObject.Create;
        Item.Add('journal', Journal);
        Item.Add('direction', Dir);
        Item.Add('verified', True);
        Cases.Add(Item);
      end;
    end;
    SaveText(Root + '/compatibility.json', RawByteString(Obj.FormatJSON + #10));
  finally
    Obj.Free;
  end;
end;

function RunSuite(Suite: TSynTestsLogged): Integer;
var
  Good: Boolean;
begin
  try
    Good := Suite.Run;
    WriteLn('NATIVE_RESULT assertions=', Suite.Assertions, ' failed=', Suite.AssertionsFailed,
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
  Mode, RootDir: string;
begin
  fpUmask(&077);
  if (ParamCount=2) and (ParamStr(1)='--snapshot') then
  begin
    O := Snapshot(ParamStr(2));
    try WriteLn(O.AsJSON); finally O.Free; end;
  end
  else if (ParamCount=2) and (ParamStr(1)='--allow') then
  begin
    AllowMigration(ParamStr(2));
    WriteLn('ORACLE_ALLOW=PASS');
  end
  else if (ParamCount=1) and (ParamStr(1)='--runtime') then
  begin
    O := OracleRuntime;
    try WriteLn(O.AsJSON); finally O.Free; end;
  end
  else if (ParamCount=0) or ((ParamCount=1) and
    ((ParamStr(1)='--normal') or (ParamStr(1)='--crash') or
     (ParamStr(1)='--crash-delete') or (ParamStr(1)='--crash-wal') or
     (ParamStr(1)='--compatibility') or (ParamStr(1)='--all'))) then
  begin
    RunFromSynTests := True;
    if ParamCount = 0 then
      Mode := '--normal'
    else
      Mode := ParamStr(1);
    RootDir := GetEnvironmentVariable('MM_ORACLE_EVIDENCE');
    if Mode = '--normal' then
      ExitCode := RunSuite(TPhysicalOracleSuite.Create('Migration Manager - native physical oracle'))
    else if Mode = '--crash' then
    begin
      ExitCode := RunSuite(TPhysicalCrashSuite.Create('Migration Manager - native SIGKILL crash recovery'));
      if (ExitCode = 0) and (RootDir <> '') then
        WriteCrashSummary(RootDir, True, True);
    end
    else if Mode = '--crash-delete' then
    begin
      ExitCode := RunSuite(TPhysicalCrashDeleteSuite.Create('Migration Manager - native SIGKILL crash recovery (DELETE)'));
      if (ExitCode = 0) and (RootDir <> '') then
        WriteCrashSummary(RootDir, True, False);
    end
    else if Mode = '--crash-wal' then
    begin
      ExitCode := RunSuite(TPhysicalCrashWalSuite.Create('Migration Manager - native SIGKILL crash recovery (WAL)'));
      if (ExitCode = 0) and (RootDir <> '') then
        WriteCrashSummary(RootDir, False, True);
    end
    else if Mode = '--compatibility' then
    begin
      ExitCode := RunSuite(TPhysicalCompatibilitySuite.Create('Migration Manager - native bidirectional compatibility'));
      if (ExitCode = 0) and (RootDir <> '') then
        WriteCompatibilitySummary(RootDir,
          GetEnvironmentVariable('MM_ORACLE_BINARY'),
          GetEnvironmentVariable('MM_REFERENCE_BIN'),
          GetEnvironmentVariable('MM_EXPECT_SQLITE_SOURCE_ID'));
    end
    else
    begin
      ExitCode := RunSuite(TPhysicalAllSuite.Create('Migration Manager - native physical & crash oracle'));
      if (ExitCode = 0) and (RootDir <> '') then
        WriteCrashSummary(RootDir, True, True);
    end;
  end
  else
    ExitCode := 2;
end.
