program MigrationPreflight;

{$mode delphi}{$H+}{$B-}

uses
  cthreads, SysUtils, Classes, BaseUnix, fpjson, jsonparser,
  mormot.core.base, mormot.core.os, mormot.core.test;

type
  TMethodExpectation = record
    Name: string;
    Count: Integer;
  end;

  TCaseExpectation = record
    Name: string;
    Methods: array of TMethodExpectation;
  end;

  TPreflightVerifier = class
  private
    FRoot: string;
    procedure CheckNoObsoleteUnits;
    procedure CheckCoreBackendBoundary;
    procedure CheckShellScripts;
    procedure CheckMarkdownLinks;
    procedure CollectFiles(const Dir, Ext: string; Recursive: Boolean; List: TStrings);
    function HasForbiddenIdentifier(const Text, Ident: string): Boolean;
    function UrlDecode(const S: string): string;
    function PathWithinRoot(const ResolvedPath: string): Boolean;
  public
    constructor Create(const ARoot: string);
    procedure VerifyAll;
    class function StripAnsi(const S: string): string;
    class procedure VerifyNativeLog(const LogText: string);
    class procedure VerifySqliteVersion(const VersionText, RequiredVersion: string);
    class procedure VerifyRuntimeJson(const JsonText, ExpectedVersion, ExpectedSourceId: string);
  end;

  TPreflightSelfTests = class(TSynTestCase)
  private
    function MakeTempRoot: string;
    procedure RemoveTree(const Dir: string);
    procedure SaveText(const FileName, Content: string);
  published
    procedure ValidNativeLogPasses;
    procedure MissingMethodFails;
    procedure WrongAssertionCountFails;
    procedure FailedAssertionLineFails;
    procedure SqliteVersionChecks;
    procedure RuntimeJsonChecks;
    procedure SourceChecksDetectDefects;
  end;

  TPreflightSelfSuite = class(TSynTestsLogged)
  published
    procedure PreflightInfrastructure;
  end;

procedure Require(Condition: Boolean; const Msg: string);
begin
  if not Condition then
    raise Exception.Create(Msg);
end;

function ReadFileUtf8(const FileName: string): string;
var
  S: TFileStream;
  Raw: RawByteString;
begin
  S := TFileStream.Create(FileName, fmOpenRead or fmShareDenyWrite);
  try
    Require(S.Size <= 16 * 1024 * 1024, 'File too large: ' + FileName);
    SetLength(Raw, S.Size);
    if Raw <> '' then
      S.ReadBuffer(Raw[1], Length(Raw));
    Result := string(Raw);
  finally
    S.Free;
  end;
end;

function FormatIntWithCommas(N: Integer): string;
var
  S: string;
  I, C: Integer;
begin
  S := IntToStr(N);
  Result := '';
  C := 0;
  for I := Length(S) downto 1 do
  begin
    if (C > 0) and (C mod 3 = 0) then
      Result := ',' + Result;
    Result := S[I] + Result;
    Inc(C);
  end;
end;

function NormalizeSpaces(const S: string): string;
var
  I: Integer;
  InSpace: Boolean;
begin
  Result := '';
  InSpace := False;
  for I := 1 to Length(S) do
  begin
    if S[I] in [' ', #9, #13, #10] then
    begin
      if (Result <> '') and not InSpace then
        Result := Result + ' ';
      InSpace := True;
    end
    else
    begin
      Result := Result + S[I];
      InSpace := False;
    end;
  end;
  Result := Trim(Result);
end;

function IsIdentChar(C: Char): Boolean;
begin
  Result := C in ['A'..'Z', 'a'..'z', '0'..'9', '_'];
end;

constructor TPreflightVerifier.Create(const ARoot: string);
begin
  inherited Create;
  FRoot := ExcludeTrailingPathDelimiter(ExpandFileName(ARoot));
  Require(DirectoryExists(FRoot), 'Root directory does not exist: ' + FRoot);
end;

function TPreflightVerifier.HasForbiddenIdentifier(const Text, Ident: string): Boolean;
var
  LowerText, LowerIdent: string;
  P, LenT, LenI, StartPos: Integer;
  BeforeOk, AfterOk: Boolean;
begin
  Result := False;
  LowerText := LowerCase(Text);
  LowerIdent := LowerCase(Ident);
  LenT := Length(LowerText);
  LenI := Length(LowerIdent);
  StartPos := 1;
  while StartPos <= LenT - LenI + 1 do
  begin
    P := Pos(LowerIdent, Copy(LowerText, StartPos, MaxInt));
    if P = 0 then
      Exit;
    P := StartPos + P - 1;
    BeforeOk := (P = 1) or not IsIdentChar(LowerText[P - 1]);
    AfterOk := (P + LenI - 1 = LenT) or not IsIdentChar(LowerText[P + LenI]);
    if BeforeOk and AfterOk then
      Exit(True);
    StartPos := P + 1;
  end;
end;

procedure TPreflightVerifier.CheckNoObsoleteUnits;
const
  Obsolete: array[0..1] of string = ('mmigration.sqlite.pas', 'mmigration.types.pas');
var
  I: Integer;
begin
  for I := Low(Obsolete) to High(Obsolete) do
    Require(not FileExists(FRoot + '/src/' + Obsolete[I]),
      'Obsolete compatibility unit: ' + Obsolete[I]);
end;

procedure TPreflightVerifier.CheckCoreBackendBoundary;
const
  CoreUnits: array[0..2] of string = (
    'mormot.ext.migration.pas',
    'mormot.ext.migration.backend.pas',
    'mormot.ext.migration.types.pas'
  );
  Forbidden: array[0..2] of string = (
    'mormot.db.raw.sqlite3',
    'TSqlDataBase',
    'TSqlRequest'
  );
var
  I, J: Integer;
  Source: string;
begin
  for I := Low(CoreUnits) to High(CoreUnits) do
  begin
    Source := ReadFileUtf8(FRoot + '/src/' + CoreUnits[I]);
    for J := Low(Forbidden) to High(Forbidden) do
      Require(not HasForbiddenIdentifier(Source, Forbidden[J]),
        'Concrete SQLite dependency (' + Forbidden[J] + ') in ' + CoreUnits[I]);
  end;
end;

procedure TPreflightVerifier.CollectFiles(const Dir, Ext: string; Recursive: Boolean; List: TStrings);
var
  SR: TSearchRec;
  Full: string;
begin
  if not DirectoryExists(Dir) then
    Exit;
  if FindFirst(IncludeTrailingPathDelimiter(Dir) + '*', faAnyFile, SR) = 0 then
  try
    repeat
      if (SR.Name = '.') or (SR.Name = '..') then
        Continue;
      Full := IncludeTrailingPathDelimiter(Dir) + SR.Name;
      if (SR.Attr and faDirectory) <> 0 then
      begin
        if Recursive then
          CollectFiles(Full, Ext, True, List);
      end
      else if SameText(ExtractFileExt(SR.Name), Ext) then
        List.Add(Full);
    until FindNext(SR) <> 0;
  finally
    FindClose(SR);
  end;
end;

procedure TPreflightVerifier.CheckShellScripts;
var
  Files: TStringList;
  I, Code: Integer;
  P: TExternalProcess;
  Err: string;
begin
  Files := TStringList.Create;
  try
    CollectFiles(FRoot + '/scripts', '.sh', False, Files);
    Files.Sort;
    for I := 0 to Files.Count - 1 do
    begin
      P := TExternalProcess.Create;
      try
        Require(P.Start(['/usr/bin/env', 'bash', '-n', TRunArg(Files[I])], '', FRoot,
          RUN_PROCESS - [roStderrMerge] + [roStderrPipe, roCloseChildren]),
          'Failed to launch bash -n for ' + Files[I]);
        Code := P.WaitFor(15000);
        if P.Running then
        begin
          P.Kill;
          P.WaitFor(5000);
        end;
        Err := Trim(string(P.ReadErrorAvailable));
        Require(P.CallbackFailures = [], 'Callback failure running bash -n');
        Require((Code = 0) and (P.ExitCode = 0),
          'bash -n failed for ' + Files[I] + ': ' + Err);
      finally
        P.Free;
      end;
    end;
  finally
    Files.Free;
  end;
end;

function TPreflightVerifier.UrlDecode(const S: string): string;
var
  I, V: Integer;
begin
  Result := '';
  I := 1;
  while I <= Length(S) do
  begin
    if (S[I] = '%') and (I + 2 <= Length(S)) and
       TryStrToInt('$' + Copy(S, I + 1, 2), V) then
    begin
      Result := Result + Chr(V);
      Inc(I, 3);
    end
    else
    begin
      Result := Result + S[I];
      Inc(I);
    end;
  end;
end;

function TPreflightVerifier.PathWithinRoot(const ResolvedPath: string): Boolean;
begin
  Result := (ResolvedPath = FRoot) or
    (Pos(FRoot + '/', ResolvedPath) = 1);
end;

function HasUrlScheme(const S: string): Boolean;
var
  Colon, I: Integer;
begin
  Colon := Pos(':', S);
  if Colon <= 1 then
    Exit(False);
  if not (S[1] in ['A'..'Z', 'a'..'z']) then
    Exit(False);
  for I := 2 to Colon - 1 do
    if not (S[I] in ['A'..'Z', 'a'..'z', '0'..'9', '+', '-', '.']) then
      Exit(False);
  Result := True;
end;

procedure TPreflightVerifier.CheckMarkdownLinks;
var
  Files: TStringList;
  I, P, CloseP, HashPos: Integer;
  Text, Target, Resolved, RelFile: string;
begin
  Files := TStringList.Create;
  try
    CollectFiles(FRoot, '.md', False, Files);
    CollectFiles(FRoot + '/docs', '.md', True, Files);
    CollectFiles(FRoot + '/examples', '.md', True, Files);
    Files.Sort;
    for I := 0 to Files.Count - 1 do
    begin
      Text := ReadFileUtf8(Files[I]);
      RelFile := Copy(Files[I], Length(FRoot) + 2, MaxInt);
      P := 1;
      while P <= Length(Text) do
      begin
        P := Pos('](', Copy(Text, P, MaxInt)) + P - 1;
        if P < 1 then
          Break;
        // Pos returned 0 if P wrapped back: check directly
        if Copy(Text, P, 2) <> '](' then
          Break;
        Inc(P, 2);
        CloseP := P;
        while (CloseP <= Length(Text)) and (Text[CloseP] <> ')') do
          Inc(CloseP);
        if CloseP > Length(Text) then
          Break;
        Target := Copy(Text, P, CloseP - P);
        P := CloseP + 1;
        HashPos := Pos('#', Target);
        if HashPos > 0 then
          Target := Copy(Target, 1, HashPos - 1);
        Target := Trim(Target);
        if (Target = '') or HasUrlScheme(Target) then
          Continue;
        Target := UrlDecode(Target);
        Resolved := ExpandFileName(IncludeTrailingPathDelimiter(ExtractFileDir(Files[I])) + Target);
        Require(PathWithinRoot(Resolved) and (FileExists(Resolved) or DirectoryExists(Resolved)),
          'Broken relative link in ' + RelFile + ': ' + Target);
      end;
    end;
  finally
    Files.Free;
  end;
end;

procedure TPreflightVerifier.VerifyAll;
begin
  CheckNoObsoleteUnits;
  CheckCoreBackendBoundary;
  CheckShellScripts;
  CheckMarkdownLinks;
end;

class function TPreflightVerifier.StripAnsi(const S: string): string;
var
  I, L: Integer;
begin
  Result := '';
  I := 1;
  L := Length(S);
  while I <= L do
  begin
    if (S[I] = #27) and (I < L) and (S[I + 1] = '[') then
    begin
      Inc(I, 2);
      while (I <= L) and not (S[I] in ['@'..'~']) do
        Inc(I);
      if I <= L then
        Inc(I);
    end
    else
    begin
      Result := Result + S[I];
      Inc(I);
    end;
  end;
end;

class procedure TPreflightVerifier.VerifyNativeLog(const LogText: string);
const
  SUCCESS_LINE = '! All tests passed successfully.';
var
  Clean: string;
  Lines, Records, Expected: TStringList;
  I, J, DoubleSpace, Subtotal, Total: Integer;
  Line, Actual, Exp: string;
  Cases: array[0..1] of TCaseExpectation;
  procedure AddMethod(var C: TCaseExpectation; const AName: string; ACount: Integer);
  var
    Idx: Integer;
  begin
    Idx := Length(C.Methods);
    SetLength(C.Methods, Idx + 1);
    C.Methods[Idx].Name := AName;
    C.Methods[Idx].Count := ACount;
  end;
begin
  Cases[0].Name := 'Migration manager tests';
  AddMethod(Cases[0], 'Upgrade and retry', 11);
  AddMethod(Cases[0], 'Typed inspection', 23);
  AddMethod(Cases[0], 'Atomic failure', 6);
  AddMethod(Cases[0], 'Reject definition drift', 4);
  AddMethod(Cases[0], 'Reject unsupported version', 6);
  AddMethod(Cases[0], 'Reject wrong family', 4);
  AddMethod(Cases[0], 'Reject registry errors', 4);
  AddMethod(Cases[0], 'Baseline at current', 9);

  Cases[1].Name := 'Migration contract tests';
  AddMethod(Cases[1], 'Sql failure', 9);
  AddMethod(Cases[1], 'Unique failure', 9);
  AddMethod(Cases[1], 'Deferred foreign key failure', 9);
  AddMethod(Cases[1], 'Reject connection policy', 9);
  AddMethod(Cases[1], 'Reject sealed registry', 3);
  AddMethod(Cases[1], 'Reject ledger gap and objects', 3);
  AddMethod(Cases[1], 'Backend boundary', 9);
  AddMethod(Cases[1], 'Instance fault isolation', 6);

  Clean := StripAnsi(LogText);
  Lines := TStringList.Create;
  Records := TStringList.Create;
  Expected := TStringList.Create;
  try
    Lines.Text := Clean;
    for I := 0 to Lines.Count - 1 do
    begin
      Line := Trim(Lines[I]);
      if (Pos('- ', Line) = 1) or (Pos('Total failed:', Line) = 1) then
      begin
        DoubleSpace := Pos('  ', Line);
        if DoubleSpace > 0 then
          Records.Add(Copy(Line, 1, DoubleSpace - 1))
        else
          Records.Add(Line);
      end
      else if Pos('Total assertions failed for all test suits:', Line) = 1 then
        Records.Add(NormalizeSpaces(Line))
      else if (Line <> '') and (Line[1] = '!') then
      begin
        Require(Line = SUCCESS_LINE, 'Native failure: ' + Line);
        Records.Add(Line);
      end;
    end;

    Total := 0;
    for I := Low(Cases) to High(Cases) do
    begin
      Subtotal := 0;
      for J := Low(Cases[I].Methods) to High(Cases[I].Methods) do
      begin
        if Cases[I].Methods[J].Count = 1 then
          Exp := '- ' + Cases[I].Methods[J].Name + ': 1 assertion passed'
        else
          Exp := '- ' + Cases[I].Methods[J].Name + ': ' +
            FormatIntWithCommas(Cases[I].Methods[J].Count) + ' assertions passed';
        Expected.Add(Exp);
        Inc(Subtotal, Cases[I].Methods[J].Count);
      end;
      Expected.Add('Total failed: 0 / ' + FormatIntWithCommas(Subtotal) +
        ' - ' + Cases[I].Name + ' PASSED');
      Inc(Total, Subtotal);
    end;
    Expected.Add('Total assertions failed for all test suits: 0 / ' + FormatIntWithCommas(Total));
    Expected.Add(SUCCESS_LINE);

    for I := 0 to Expected.Count - 1 do
    begin
      if I < Records.Count then
        Actual := Records[I]
      else
        Actual := '(missing)';
      Require(Actual = Expected[I],
        'Expected native result "' + Expected[I] + '", got "' + Actual + '"');
    end;
    Require(Records.Count = Expected.Count, 'Extra native result records');
  finally
    Expected.Free;
    Records.Free;
    Lines.Free;
  end;
end;

class procedure TPreflightVerifier.VerifySqliteVersion(const VersionText, RequiredVersion: string);
var
  Parts: TStringList;
  Major, Minor, Patch: Integer;
  Ok: Boolean;
begin
  Parts := TStringList.Create;
  try
    Parts.Delimiter := '.';
    Parts.StrictDelimiter := True;
    Parts.DelimitedText := Trim(VersionText);
    Ok := (Parts.Count = 3) and
      TryStrToInt(Parts[0], Major) and
      TryStrToInt(Parts[1], Minor) and
      TryStrToInt(Parts[2], Patch) and
      (Major = 3) and (Minor >= 0) and (Patch >= 0);
    Require(Ok, 'Invalid SQLite version string: ' + VersionText);
    Require((Major > 3) or ((Major = 3) and ((Minor > 51) or ((Minor = 51) and (Patch >= 3)))),
      'Require SQLite >=3.51.3 for this WAL/multiprocess campaign; got ' + VersionText);
    if RequiredVersion <> '' then
      Require(Trim(VersionText) = Trim(RequiredVersion),
        'Required SQLite ' + RequiredVersion + ', got ' + VersionText);
  finally
    Parts.Free;
  end;
end;

class procedure TPreflightVerifier.VerifyRuntimeJson(const JsonText, ExpectedVersion, ExpectedSourceId: string);
var
  D: TJSONData;
  O: TJSONObject;
  V, S: TJSONData;
begin
  D := GetJSON(JsonText);
  try
    Require((D <> nil) and (D.JSONType = jtObject), 'Runtime JSON must be an object');
    O := TJSONObject(D);
    V := O.Find('sqlite');
    S := O.Find('sqlite_source_id');
    Require((V <> nil) and (S <> nil), 'Missing sqlite or sqlite_source_id in runtime JSON');
    Require((V.AsString = ExpectedVersion) and (S.AsString = ExpectedSourceId),
      'SQLite runtime mismatch: got ' + V.AsString + ' / ' + S.AsString +
      ', expected ' + ExpectedVersion + ' / ' + ExpectedSourceId);
  finally
    D.Free;
  end;
end;

{ TPreflightSelfTests }

function TPreflightSelfTests.MakeTempRoot: string;
var
  G: TGUID;
begin
  Require(CreateGUID(G) = 0, 'GUID generation failed');
  Result := '/tmp/mm-preflight-test-' + GUIDToString(G);
  Require(fpMkdir(PChar(Result), &700) = 0, 'Cannot create temp test dir');
end;

procedure TPreflightSelfTests.RemoveTree(const Dir: string);
var
  SR: TSearchRec;
  Full: string;
begin
  if not DirectoryExists(Dir) then
    Exit;
  if FindFirst(IncludeTrailingPathDelimiter(Dir) + '*', faAnyFile, SR) = 0 then
  try
    repeat
      if (SR.Name = '.') or (SR.Name = '..') then
        Continue;
      Full := IncludeTrailingPathDelimiter(Dir) + SR.Name;
      if (SR.Attr and faDirectory) <> 0 then
        RemoveTree(Full)
      else
        DeleteFile(Full);
    until FindNext(SR) <> 0;
  finally
    FindClose(SR);
  end;
  RemoveDir(Dir);
end;

procedure TPreflightSelfTests.SaveText(const FileName, Content: string);
var
  S: TFileStream;
  Raw: RawByteString;
begin
  ForceDirectories(ExtractFileDir(FileName));
  Raw := RawByteString(Content);
  S := TFileStream.Create(FileName, fmCreate);
  try
    if Raw <> '' then
      S.WriteBuffer(Raw[1], Length(Raw));
  finally
    S.Free;
  end;
end;

function SampleGoodNativeLog: string;
begin
  Result :=
    '1. Migration' + LineEnding +
    ' 1.1. Migration manager tests:' + LineEnding +
    '  - Upgrade and retry: 11 assertions passed  1.00ms' + LineEnding +
    '  - Typed inspection: 23 assertions passed  1.00ms' + LineEnding +
    '  - Atomic failure: 6 assertions passed  1.00ms' + LineEnding +
    '  - Reject definition drift: 4 assertions passed  1.00ms' + LineEnding +
    '  - Reject unsupported version: 6 assertions passed  1.00ms' + LineEnding +
    '  - Reject wrong family: 4 assertions passed  1.00ms' + LineEnding +
    '  - Reject registry errors: 4 assertions passed  1.00ms' + LineEnding +
    '  - Baseline at current: 9 assertions passed  1.00ms' + LineEnding +
    '  Total failed: 0 / 67 - Migration manager tests PASSED  8.00ms' + LineEnding +
    ' 1.2. Migration contract tests:' + LineEnding +
    '  - Sql failure: 9 assertions passed  1.00ms' + LineEnding +
    '  - Unique failure: 9 assertions passed  1.00ms' + LineEnding +
    '  - Deferred foreign key failure: 9 assertions passed  1.00ms' + LineEnding +
    '  - Reject connection policy: 9 assertions passed  1.00ms' + LineEnding +
    '  - Reject sealed registry: 3 assertions passed  1.00ms' + LineEnding +
    '  - Reject ledger gap and objects: 3 assertions passed  1.00ms' + LineEnding +
    '  - Backend boundary: 9 assertions passed  1.00ms' + LineEnding +
    '  - Instance fault isolation: 6 assertions passed  1.00ms' + LineEnding +
    '  Total failed: 0 / 57 - Migration contract tests PASSED  8.00ms' + LineEnding +
    'Total assertions failed for all test suits:  0 / 124' + LineEnding +
    #27'[1;32m! All tests passed successfully.' + #27'[0m' + LineEnding;
end;

procedure TPreflightSelfTests.ValidNativeLogPasses;
begin
  TPreflightVerifier.VerifyNativeLog(SampleGoodNativeLog);
  Check(True, 'Valid native log accepted');
end;

procedure TPreflightSelfTests.MissingMethodFails;
var
  Bad: string;
  Raised: Boolean;
begin
  Bad := StringReplace(SampleGoodNativeLog,
    '  - Baseline at current: 9 assertions passed  1.00ms' + LineEnding, '', []);
  Raised := False;
  try
    TPreflightVerifier.VerifyNativeLog(Bad);
  except
    on E: Exception do
      Raised := True;
  end;
  Check(Raised, 'Missing method must be rejected');
end;

procedure TPreflightSelfTests.WrongAssertionCountFails;
var
  Bad: string;
  Raised: Boolean;
begin
  Bad := StringReplace(SampleGoodNativeLog, 'Upgrade and retry: 11 assertions',
    'Upgrade and retry: 10 assertions', []);
  Raised := False;
  try
    TPreflightVerifier.VerifyNativeLog(Bad);
  except
    on E: Exception do
      Raised := True;
  end;
  Check(Raised, 'Wrong assertion count must be rejected');
end;

procedure TPreflightSelfTests.FailedAssertionLineFails;
var
  Bad: string;
  Raised: Boolean;
begin
  Bad := SampleGoodNativeLog + '! Some tests FAILED: please correct the code.' + LineEnding;
  Raised := False;
  try
    TPreflightVerifier.VerifyNativeLog(Bad);
  except
    on E: Exception do
      Raised := True;
  end;
  Check(Raised, 'Failure marker line must be rejected');
end;

procedure TPreflightSelfTests.SqliteVersionChecks;
var
  Raised: Boolean;
begin
  TPreflightVerifier.VerifySqliteVersion('3.51.3', '');
  TPreflightVerifier.VerifySqliteVersion('3.54.1', '3.54.1');
  Check(True, 'Valid SQLite versions accepted');
  Raised := False;
  try
    TPreflightVerifier.VerifySqliteVersion('3.51.2', '');
  except
    on E: Exception do
      Raised := True;
  end;
  Check(Raised, 'SQLite < 3.51.3 rejected');
  Raised := False;
  try
    TPreflightVerifier.VerifySqliteVersion('3.54.1', '3.51.3');
  except
    on E: Exception do
      Raised := True;
  end;
  Check(Raised, 'SQLite exact version mismatch rejected');
end;

procedure TPreflightSelfTests.RuntimeJsonChecks;
var
  Raised: Boolean;
begin
  TPreflightVerifier.VerifyRuntimeJson(
    '{"sqlite":"3.54.1","sqlite_source_id":"abc-123"}', '3.54.1', 'abc-123');
  Check(True, 'Matching runtime JSON accepted');
  Raised := False;
  try
    TPreflightVerifier.VerifyRuntimeJson(
      '{"sqlite":"3.54.1","sqlite_source_id":"other"}', '3.54.1', 'abc-123');
  except
    on E: Exception do
      Raised := True;
  end;
  Check(Raised, 'Mismatched source ID rejected');
end;

procedure TPreflightSelfTests.SourceChecksDetectDefects;
var
  Root: string;
  V: TPreflightVerifier;
  Raised: Boolean;
begin
  Root := MakeTempRoot;
  try
    SaveText(Root + '/src/mormot.ext.migration.pas', 'unit mormot.ext.migration; interface implementation end.');
    SaveText(Root + '/src/mormot.ext.migration.backend.pas', 'unit mormot.ext.migration.backend; interface implementation end.');
    SaveText(Root + '/src/mormot.ext.migration.types.pas', 'unit mormot.ext.migration.types; interface implementation end.');
    SaveText(Root + '/scripts/ok.sh', '#!/usr/bin/env bash' + LineEnding + 'echo ok' + LineEnding);
    SaveText(Root + '/README.md', 'See [doc](docs/guide.md) and [web](https://example.com).' + LineEnding);
    SaveText(Root + '/docs/guide.md', '# Guide' + LineEnding);

    V := TPreflightVerifier.Create(Root);
    try
      V.VerifyAll;
      Check(True, 'Clean synthetic tree passes preflight');

      // Defect 1: forbidden SQLite reference in core unit
      SaveText(Root + '/src/mormot.ext.migration.pas', 'uses TSqlDataBase;');
      Raised := False;
      try
        V.VerifyAll;
      except
        on E: Exception do Raised := True;
      end;
      Check(Raised, 'Concrete SQLite dependency in core unit rejected');
      SaveText(Root + '/src/mormot.ext.migration.pas', 'unit mormot.ext.migration; interface implementation end.');

      // Defect 2: broken Markdown link
      SaveText(Root + '/README.md', 'Broken [link](docs/missing.md).' + LineEnding);
      Raised := False;
      try
        V.VerifyAll;
      except
        on E: Exception do Raised := True;
      end;
      Check(Raised, 'Broken relative Markdown link rejected');
      SaveText(Root + '/README.md', 'See [doc](docs/guide.md).' + LineEnding);

      // Defect 3: obsolete compatibility unit
      SaveText(Root + '/src/mmigration.sqlite.pas', 'unit obsolete;');
      Raised := False;
      try
        V.VerifyAll;
      except
        on E: Exception do Raised := True;
      end;
      Check(Raised, 'Obsolete compatibility unit rejected');
    finally
      V.Free;
    end;
  finally
    RemoveTree(Root);
  end;
end;

procedure TPreflightSelfSuite.PreflightInfrastructure;
begin
  AddCase(TPreflightSelfTests);
end;

var
  Verifier: TPreflightVerifier;
  Suite: TPreflightSelfSuite;
  Good: Boolean;
  RootDir, ReqVer: string;
begin
  fpUmask(&077);
  try
    if (ParamCount = 0) or ((ParamCount >= 1) and (ParamStr(1) = '--source')) then
    begin
      if (ParamCount = 2) and (ParamStr(1) = '--source') then
        RootDir := ParamStr(2)
      else
      begin
        Require((ParamCount = 0) or (ParamCount = 1), 'Usage: migration-preflight [--source [ROOT]]');
        RootDir := GetCurrentDir;
      end;
      Verifier := TPreflightVerifier.Create(RootDir);
      try
        Verifier.VerifyAll;
      finally
        Verifier.Free;
      end;
      WriteLn('===== SOURCE PREFLIGHT PASS =====');
    end
    else if (ParamCount = 2) and (ParamStr(1) = '--native-log') then
    begin
      TPreflightVerifier.VerifyNativeLog(ReadFileUtf8(ParamStr(2)));
      WriteLn('===== NATIVE COMPLETENESS PASS =====');
    end
    else if ((ParamCount = 2) or (ParamCount = 3)) and (ParamStr(1) = '--check-sqlite') then
    begin
      if ParamCount = 3 then
        ReqVer := ParamStr(3)
      else
        ReqVer := '';
      TPreflightVerifier.VerifySqliteVersion(ParamStr(2), ReqVer);
      WriteLn('SQLITE_VERSION_CHECK=PASS');
    end
    else if (ParamCount = 4) and (ParamStr(1) = '--check-runtime') then
    begin
      TPreflightVerifier.VerifyRuntimeJson(ReadFileUtf8(ParamStr(2)), ParamStr(3), ParamStr(4));
      WriteLn('SQLITE_RUNTIME_CHECK=PASS');
    end
    else if (ParamCount = 1) and (ParamStr(1) = '--self-test') then
    begin
      RunFromSynTests := True;
      Suite := TPreflightSelfSuite.Create('Migration Manager - native preflight self-tests');
      try
        Good := Suite.Run;
        WriteLn('PREFLIGHT_SELFTEST assertions=', Suite.Assertions,
          ' failed=', Suite.AssertionsFailed, ' cases_failed=', Suite.FailedCount);
        if not Good or (Suite.Assertions = 0) or (Suite.AssertionsFailed <> 0) or
           (Suite.FailedCount <> 0) then
          ExitCode := 1;
      finally
        Suite.Free;
      end;
    end
    else
    begin
      WriteLn(StdErr, 'Usage: migration-preflight [--source [ROOT] | --native-log FILE | ' +
        '--check-sqlite VER [REQ] | --check-runtime JSON VER SRCID | --self-test]');
      ExitCode := 2;
    end;
  except
    on E: Exception do
    begin
      WriteLn(StdErr, 'PREFLIGHT_FAIL: ', E.ClassName, ': ', E.Message);
      ExitCode := 1;
    end;
  end;
end.
