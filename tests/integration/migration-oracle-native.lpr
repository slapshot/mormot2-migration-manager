program MigrationOracleNative;

{$mode delphi}{$H+}{$B-}

uses
  cthreads, SysUtils, Classes, BaseUnix, fpjson, jsonparser,
  mormot.core.base, mormot.core.os, mormot.core.test,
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

type
  TPhysicalOracleTests = class(TSynTestCase)
  private
    FBinary, FEvidence, FFixture, FSelf, FVersion, FSourceId: string;
    procedure Must(Condition: Boolean; const Msg: string);
    function RunChild(const Args: array of TRunArg; const LabelText: string;
      Native: Boolean = True): RawByteString;
    function Action(const Name, Journal: string): TJSONObject;
    function State(const LabelText: string): TJSONObject;
    procedure EqualJson(Actual: TJSONData; const Expected, Msg: string);
    procedure SameExcept(A, B: TJSONObject; const Excluded: string);
    procedure ValidCommon(S: TJSONObject; const Journal: string; Version: Integer);
    procedure ValidLedger(Row: TJSONArray; ToV, FromV: Integer; const ID, Hash: string);
    procedure ValidPlan(Plan: TJSONObject);
    procedure ValidCommitted(BeforeState, AfterState: TJSONObject; const Journal: string);
    procedure RunCase(const Journal: string);
  published
    procedure DeleteJournal;
    procedure WalJournal;
  end;

  TPhysicalOracleSuite = class(TSynTestsLogged)
  published
    procedure PhysicalDatabase;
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
    Require(S.Size <= 16 * 1024 * 1024, 'Evidence file too large');
    SetLength(Result, S.Size);
    if Result <> '' then
      S.ReadBuffer(Result[1], Length(Result));
  finally
    S.Free;
  end;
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

procedure TPhysicalOracleTests.Must(Condition: Boolean; const Msg: string);
begin
  if not Check(Condition, Msg) then
    raise Exception.Create(Msg);
end;

function TPhysicalOracleTests.RunChild(const Args: array of TRunArg;
  const LabelText: string; Native: Boolean): RawByteString;
var
  P: TExternalProcess;
  ChildArgs: array of TRunArg;
  Heap, Err: string;
  L: TStringList;
  I, Code, ZeroLines: Integer;
begin
  Heap := FEvidence + '/' + LabelText + '.heap.log';
  // env(1) replaces inherited names rather than appending duplicates.
  // Arguments remain literal; no shell and no process-global env mutation.
  SetLength(ChildArgs, Length(Args) + 7);
  ChildArgs[0] := '/usr/bin/env';
  ChildArgs[1] := '-u';
  ChildArgs[2] := 'HEAPTRC';
  ChildArgs[3] := '-u';
  ChildArgs[4] := 'MM_MIGRATION_LAB_ROOT';
  ChildArgs[5] := TRunArg('MM_MIGRATION_LAB_ROOT=' + FFixture);
  ChildArgs[6] := TRunArg('HEAPTRC=log=' + Heap);
  for I := 0 to High(Args) do
    ChildArgs[I+7] := Args[I];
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

function TPhysicalOracleTests.Action(const Name, Journal: string): TJSONObject;
var L: TStringList; I, Plans, Passes, Versions, Sources, Journals, Failures: Integer;
    S, PlanText: string;
begin
  Result := nil;
  L := TStringList.Create;
  try
    L.Text := string(RunChild([TRunArg(FBinary), '--migration-manager-lab',
      TRunArg(Name), TRunArg(Journal)], Name));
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

function TPhysicalOracleTests.State(const LabelText: string): TJSONObject;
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

procedure TPhysicalOracleTests.EqualJson(Actual: TJSONData; const Expected, Msg: string);
var E: TJSONData;
begin
  E := GetJSON(Expected);
  try
    Must(JsonEqual(Actual,E), Msg);
  finally
    E.Free;
  end;
end;

procedure TPhysicalOracleTests.SameExcept(A, B: TJSONObject; const Excluded: string);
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

procedure TPhysicalOracleTests.ValidCommon(S: TJSONObject; const Journal: string; Version: Integer);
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

procedure TPhysicalOracleTests.ValidLedger(Row: TJSONArray; ToV, FromV: Integer;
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

procedure TPhysicalOracleTests.ValidPlan(Plan: TJSONObject);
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

procedure TPhysicalOracleTests.ValidCommitted(BeforeState, AfterState: TJSONObject;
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

procedure TPhysicalOracleTests.RunCase(const Journal: string);
var
  G: TGUID;
  BeforeState, FailedState, AllowedState, AfterState, ReplayedState,
    FailedPlan, AppliedPlan, Replay: TJSONObject;
  Ledger, Cols: TJSONArray;
  Root, Suffix: string;
  I: Integer;
const Suffixes: array[0..3] of string = ('','-wal','-shm','-journal');
begin
  FBinary := GetEnvironmentVariable('MM_ORACLE_BINARY');
  FSelf := ExpandFileName(ParamStr(0));
  Root := GetEnvironmentVariable('MM_ORACLE_EVIDENCE');
  FVersion := GetEnvironmentVariable('MM_EXPECT_SQLITE_VERSION');
  FSourceId := GetEnvironmentVariable('MM_EXPECT_SQLITE_SOURCE_ID');
  Must((FBinary<>'') and (FBinary=ExpandFileName(FBinary)) and FileExists(FBinary)
    and (Root<>'') and (Root=ExpandFileName(Root)) and DirectoryExists(Root)
    and (FVersion<>'') and (FSourceId<>''), 'absolute test environment');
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
    Suffix := string(RunChild([TRunArg(FSelf),'--allow',TRunArg(FFixture+'/fixture.sqlite3')],'allow'));
    Must(Trim(Suffix)='ORACLE_ALLOW=PASS','independent gate mutation');
    AllowedState := State('03-allowed');
    SameExcept(BeforeState,AllowedState,'gate');
    EqualJson(Field(AllowedState,'gate'),'[[1,1]]','allowed gate');
    AppliedPlan := Action('apply',Journal);
    ValidPlan(AppliedPlan);
    Must(JsonEqual(AppliedPlan,FailedPlan),'same retry plan');
    AfterState := State('04-after-commit');
    ValidCommitted(BeforeState,AfterState,Journal);
    Replay := Action('replay',Journal);
    EqualJson(Field(Replay,'family'),'"migration-lab"','replay family');
    EqualJson(Field(Replay,'targetVersion'),'2','replay target');
    EqualJson(Field(Replay,'currentVersion'),'2','replay current');
    EqualJson(Field(Replay,'pending'),'0','replay pending');
    EqualJson(Field(Replay,'migrations'),'[]','replay steps');
    EqualJson(Field(Replay,'hasHistory'),'true','replay history');
    ReplayedState := State('05-after-replay');
    SameExcept(AfterState,ReplayedState,'');
    WriteLn;
    WriteLn('MM_NATIVE_ORACLE_CASE journal=',Journal,' snapshots=5 result=PASS');
  finally
    Replay.Free; AppliedPlan.Free; FailedPlan.Free; ReplayedState.Free;
    AfterState.Free; AllowedState.Free; FailedState.Free; BeforeState.Free;
    for I:=0 to 3 do
      if FileExists(FFixture+'/fixture.sqlite3'+Suffixes[I]) then
        Require(DeleteFile(FFixture+'/fixture.sqlite3'+Suffixes[I]),'Fixture cleanup failed');
    Require(DeleteFile(FFixture+'/lab.owner'),'Fixture marker cleanup failed');
    Require(RemoveDir(FFixture),'Fixture directory cleanup failed');
  end;
end;

procedure TPhysicalOracleTests.DeleteJournal;
begin RunCase('delete'); end;
procedure TPhysicalOracleTests.WalJournal;
begin RunCase('wal'); end;

procedure TPhysicalOracleSuite.PhysicalDatabase;
begin AddCase(TPhysicalOracleTests); end;

var O: TJSONObject; Suite: TPhysicalOracleSuite; Good: Boolean;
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
  else if ParamCount=0 then
  begin
    RunFromSynTests := True;
    Suite := TPhysicalOracleSuite.Create('Migration Manager - native physical oracle');
    try
      Good := Suite.Run;
      WriteLn('NATIVE_RESULT assertions=',Suite.Assertions,' failed=',Suite.AssertionsFailed,
        ' cases_failed=',Suite.FailedCount);
      if not Good or (Suite.Assertions=0) or (Suite.AssertionsFailed<>0) or
        (Suite.FailedCount<>0) then ExitCode:=1;
    finally Suite.Free; end;
  end
  else
    ExitCode := 2;
end.
