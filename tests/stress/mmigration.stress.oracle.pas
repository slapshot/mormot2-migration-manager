unit mmigration.stress.oracle;

{$mode delphi}{$H+}

interface

uses fpjson;

function SeedStressFixture(const Root, Journal: string; Rows, Allowed: Integer): Int64;
procedure AllowStressMigration(const FileName: string);
function StressSnapshot(const FileName, Journal, Workload: string;
  Rows, Steps, Version, Allowed: Integer): TJSONObject;
function StressOracleRuntime: TJSONObject;

implementation

uses SysUtils, Classes, BaseUnix, ctypes, jsonparser, mormot.core.base, mormot.core.os, mormot.crypt.core;

const
  SQLITE_LIB = 'sqlite3';
  SQLITE_OK = 0;
  SQLITE_ROW = 100;
  SQLITE_DONE = 101;
  SQLITE_INTEGER = 1;
  SQLITE_TEXT = 3;
  SQLITE_NULL = 5;
  SQLITE_OPEN_READWRITE = 2;
  SQLITE_OPEN_CREATE = 4;
  OWNER_MARKER = 'LAB-MIGRATION-01'#10;
  APP_ID = 1234567;
  FAMILY = 'migration-stress';
  MANIFEST = 'migration-stress-base-v1';
  HISTORY_DDL =
    'CREATE TABLE SchemaMigration(' +
    'ToVersion INTEGER PRIMARY KEY,FromVersion INTEGER NOT NULL,' +
    'MigrationId TEXT NOT NULL UNIQUE,DefinitionHash TEXT NOT NULL,' +
    'AppliedAtUtc TEXT NOT NULL,DurationMs INTEGER NOT NULL CHECK(DurationMs>=0),' +
    'BuildId TEXT NOT NULL,CHECK(FromVersion<=ToVersion)) STRICT';

function sqlite3_open_v2(Name: PAnsiChar; var DB: Pointer; Flags: cint;
  Vfs: PAnsiChar): cint; cdecl; external SQLITE_LIB;
function sqlite3_close(DB: Pointer): cint; cdecl; external SQLITE_LIB;
function sqlite3_errmsg(DB: Pointer): PAnsiChar; cdecl; external SQLITE_LIB;
function sqlite3_exec(DB: Pointer; SQL: PAnsiChar; Callback, Context,
  ErrorMsg: Pointer): cint; cdecl; external SQLITE_LIB;
function sqlite3_prepare_v2(DB: Pointer; SQL: PAnsiChar; Bytes: cint;
  var Stmt: Pointer; Tail: Pointer): cint; cdecl; external SQLITE_LIB;
function sqlite3_step(Stmt: Pointer): cint; cdecl; external SQLITE_LIB;
function sqlite3_finalize(Stmt: Pointer): cint; cdecl; external SQLITE_LIB;
function sqlite3_column_count(Stmt: Pointer): cint; cdecl; external SQLITE_LIB;
function sqlite3_column_type(Stmt: Pointer; Col: cint): cint; cdecl; external SQLITE_LIB;
function sqlite3_column_int64(Stmt: Pointer; Col: cint): cint64; cdecl; external SQLITE_LIB;
function sqlite3_column_text(Stmt: Pointer; Col: cint): PAnsiChar; cdecl; external SQLITE_LIB;
function sqlite3_column_bytes(Stmt: Pointer; Col: cint): cint; cdecl; external SQLITE_LIB;
function sqlite3_changes(DB: Pointer): cint; cdecl; external SQLITE_LIB;

procedure Require(Condition: Boolean; const Msg: string);
begin
  if not Condition then
    raise Exception.Create(Msg);
end;

function JsonEqual(A, B: TJSONData): Boolean;
var
  I: Integer;
  Other: TJSONData;
begin
  if (A = nil) or (B = nil) then
    Exit(A = B);
  if A.JSONType <> B.JSONType then
    Exit(False);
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

procedure RequireJson(Actual: TJSONData; const ExpectedJson, Msg: string);
var
  Exp: TJSONData;
begin
  Exp := GetJSON(ExpectedJson);
  try
    Require(JsonEqual(Actual, Exp), Msg + ' (got ' + Actual.AsJSON + ')');
  finally
    Exp.Free;
  end;
end;

function FrameDigest(const Parts: array of string): string;
var
  I: Integer;
  Payload, Data: RawByteString;
begin
  Payload := '';
  for I := Low(Parts) to High(Parts) do
  begin
    Data := RawByteString(Parts[I]);
    Payload := Payload + RawByteString(IntToStr(Length(Data))) + ':' + Data;
  end;
  Result := LowerCase(string(Sha256(Payload)));
end;

function BaseHash: string;
var
  Inner: string;
begin
  Inner := FrameDigest(['baseline-v1', FAMILY, IntToStr(APP_ID), '1', MANIFEST, HISTORY_DDL]);
  Result := FrameDigest([Inner, '1']);
end;

procedure ExpectedStep(const Workload: string; Rows, StepIndex: Integer;
  out MigId, Checksum: string);
var
  CheckSql: string;
begin
  if Workload = 'bulk' then
  begin
    MigId := 'bulk-v2';
    CheckSql := 'SELECT Allowed=1 AND (SELECT count(*) FROM Item WHERE Score=ID*7)=' +
      IntToStr(Rows) + ' FROM TestGate WHERE ID=1';
    Checksum := FrameDigest([
      'sql-v1', FAMILY, 'bulk-v2', '1', '2', '3',
      'ALTER TABLE Item ADD COLUMN Score INTEGER NOT NULL DEFAULT 0',
      'UPDATE Item SET Score=ID*7,Payload=printf(''%0128d'',ID+1)',
      'CREATE UNIQUE INDEX IX_Item_Score ON Item(Score)',
      '1', CheckSql
    ]);
  end
  else
  begin
    MigId := 'chain-' + IntToStr(StepIndex);
    CheckSql := 'SELECT (SELECT Value FROM ChainState WHERE ID=1)=' + IntToStr(StepIndex);
    if StepIndex = 2 then
      CheckSql := CheckSql + ' AND (SELECT Allowed FROM TestGate WHERE ID=1)=1';
    Checksum := FrameDigest([
      'sql-v1', FAMILY, MigId, IntToStr(StepIndex), IntToStr(StepIndex + 1), '1',
      'UPDATE ChainState SET Value=Value+1 WHERE ID=1',
      '1', CheckSql
    ]);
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

procedure ValidateFixture(const FileName: string; MustExist: Boolean);
var
  Root, Marker: string;
  S: Stat;
  Stream: TFileStream;
  Content: RawByteString;
begin
  Root := ExtractFileDir(FileName);
  Require((FileName = ExpandFileName(FileName)) and
    (ExtractFileName(FileName) = 'fixture.sqlite3') and
    (Pos('lab-migration-01-', ExtractFileName(Root)) = 1),
    'Invalid fixture path');
  Require(fpLstat(PChar(Root), S) = 0, 'Fixture directory missing');
  Require(FPS_ISDIR(S.st_mode) and (S.st_uid = fpGetEUid) and
    ((S.st_mode and &077) = 0), 'Fixture directory not private');
  Marker := IncludeTrailingPathDelimiter(Root) + 'lab.owner';
  Require(fpLstat(PChar(Marker), S) = 0, 'Fixture marker missing');
  Require(FPS_ISREG(S.st_mode) and (S.st_uid = fpGetEUid) and
    (S.st_size = Length(OWNER_MARKER)), 'Invalid fixture marker');
  Stream := TFileStream.Create(Marker, fmOpenRead or fmShareDenyWrite);
  try
    SetLength(Content, Length(OWNER_MARKER));
    Stream.ReadBuffer(Content[1], Length(Content));
    Require(Content = OWNER_MARKER, 'Fixture marker mismatch');
  finally
    Stream.Free;
  end;
  if MustExist then
  begin
    Require(fpLstat(PChar(FileName), S) = 0, 'Fixture database missing');
    Require(FPS_ISREG(S.st_mode) and (S.st_uid = fpGetEUid) and
      (S.st_nlink = 1), 'Invalid fixture database');
  end
  else
    Require(fpLstat(PChar(FileName), S) <> 0, 'Fixture already exists');
end;

type
  TStressOracleDB = class
  private
    FDB: Pointer;
    procedure CheckCode(Code: cint);
  public
    constructor Create(const FileName: string; CreateNew, MemoryOnly: Boolean);
    destructor Destroy; override;
    procedure Exec(const SQL: RawByteString);
    function Rows(const SQL: RawByteString): TJSONArray;
    function Scalar(const SQL: RawByteString): TJSONData;
    function ScalarInt(const SQL: RawByteString): Int64;
    function ScalarStr(const SQL: RawByteString): string;
  end;

constructor TStressOracleDB.Create(const FileName: string; CreateNew, MemoryOnly: Boolean);
var
  Flags: cint;
begin
  inherited Create;
  Flags := SQLITE_OPEN_READWRITE;
  if MemoryOnly then
  begin
    Require(FileName = ':memory:', 'Invalid memory database');
    Flags := Flags or SQLITE_OPEN_CREATE;
  end
  else
  begin
    ValidateFixture(FileName, not CreateNew);
    if CreateNew then
      Flags := Flags or SQLITE_OPEN_CREATE;
  end;
  CheckCode(sqlite3_open_v2(PAnsiChar(FileName), FDB, Flags, nil));
end;

destructor TStressOracleDB.Destroy;
begin
  if FDB <> nil then
    sqlite3_close(FDB);
  inherited Destroy;
end;

procedure TStressOracleDB.CheckCode(Code: cint);
begin
  if Code <> SQLITE_OK then
    if FDB = nil then
      raise Exception.CreateFmt('SQLite error %d', [Code])
    else
      raise Exception.CreateFmt('SQLite error %d: %s', [Code, string(sqlite3_errmsg(FDB))]);
end;

procedure TStressOracleDB.Exec(const SQL: RawByteString);
begin
  CheckCode(sqlite3_exec(FDB, PAnsiChar(SQL), nil, nil, nil));
end;

function TStressOracleDB.Rows(const SQL: RawByteString): TJSONArray;
var
  Stmt: Pointer;
  Code, Col, N: cint;
  Row: TJSONArray;
  Value: RawByteString;
  P: PAnsiChar;
begin
  Stmt := nil;
  Result := TJSONArray.Create;
  try
    try
      CheckCode(sqlite3_prepare_v2(FDB, PAnsiChar(SQL), -1, Stmt, nil));
      repeat
        Code := sqlite3_step(Stmt);
        if Code = SQLITE_DONE then
          Break;
        if Code <> SQLITE_ROW then
          CheckCode(Code);
        Row := TJSONArray.Create;
        Result.Add(Row);
        for Col := 0 to sqlite3_column_count(Stmt) - 1 do
          case sqlite3_column_type(Stmt, Col) of
            SQLITE_INTEGER: Row.Add(Int64(sqlite3_column_int64(Stmt, Col)));
            SQLITE_NULL: Row.Add(TJSONNull.Create);
            SQLITE_TEXT:
              begin
                P := sqlite3_column_text(Stmt, Col);
                N := sqlite3_column_bytes(Stmt, Col);
                Require((N = 0) or (P <> nil), 'SQLite text conversion failed');
                SetString(Value, P, N);
                Row.Add(string(Value));
              end;
          else
            raise Exception.Create('Unexpected SQLite storage class');
          end;
      until False;
    finally
      if Stmt <> nil then
        sqlite3_finalize(Stmt);
    end;
  except
    Result.Free;
    raise;
  end;
end;

function TStressOracleDB.Scalar(const SQL: RawByteString): TJSONData;
var R: TJSONArray;
begin
  R := Rows(SQL);
  try
    Require((R.Count = 1) and (TJSONArray(R.Items[0]).Count = 1), 'Expected one SQL scalar');
    Result := TJSONArray(R.Items[0]).Items[0].Clone;
  finally
    R.Free;
  end;
end;

function TStressOracleDB.ScalarInt(const SQL: RawByteString): Int64;
var D: TJSONData;
begin
  D := Scalar(SQL);
  try
    Result := D.AsInt64;
  finally
    D.Free;
  end;
end;

function TStressOracleDB.ScalarStr(const SQL: RawByteString): string;
var D: TJSONData;
begin
  D := Scalar(SQL);
  try
    Result := D.AsString;
  finally
    D.Free;
  end;
end;

function SeedStressFixture(const Root, Journal: string; Rows, Allowed: Integer): Int64;
var
  Marker, DbPath: string;
  S: TFileStream;
  Raw: RawByteString;
  DB: TStressOracleDB;
  StartUs, EndUs: Int64;
begin
  Marker := IncludeTrailingPathDelimiter(Root) + 'lab.owner';
  Raw := OWNER_MARKER;
  S := TFileStream.Create(Marker, fmCreate);
  try
    S.WriteBuffer(Raw[1], Length(Raw));
  finally
    S.Free;
  end;
  DbPath := IncludeTrailingPathDelimiter(Root) + 'fixture.sqlite3';
  QueryPerformanceMicroSeconds(StartUs);
  DB := TStressOracleDB.Create(DbPath, True, False);
  try
    DB.Exec('PRAGMA page_size=4096');
    Require(SameText(DB.ScalarStr(RawByteString('PRAGMA journal_mode=' + Journal)), Journal),
      'Seed journal mismatch');
    DB.Exec('PRAGMA synchronous=FULL');
    DB.Exec('PRAGMA foreign_keys=ON');
    DB.Exec('BEGIN IMMEDIATE');
    try
      DB.Exec(RawByteString('PRAGMA application_id=' + IntToStr(APP_ID)));
      DB.Exec('PRAGMA user_version=1');
      DB.Exec('CREATE TABLE Item(ID INTEGER PRIMARY KEY,Payload TEXT NOT NULL)');
      DB.Exec('CREATE TABLE Child(ID INTEGER PRIMARY KEY,ItemID INTEGER NOT NULL REFERENCES Item(ID))');
      DB.Exec('CREATE TABLE TestGate(ID INTEGER PRIMARY KEY,Allowed INTEGER NOT NULL CHECK(Allowed IN (0,1)))');
      DB.Exec('CREATE TABLE ChainState(ID INTEGER PRIMARY KEY,Value INTEGER NOT NULL)');
      DB.Exec('INSERT INTO ChainState VALUES(1,0)');
      DB.Exec(RawByteString('INSERT INTO TestGate VALUES(1,' + IntToStr(Allowed) + ')'));
      DB.Exec(RawByteString(
        'WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i<' +
        IntToStr(Rows) + ') INSERT INTO Item SELECT i,printf(''%0128d'',i) FROM n'));
      DB.Exec('INSERT INTO Child VALUES(1,1)');
      DB.Exec('COMMIT');
    except
      DB.Exec('ROLLBACK');
      raise;
    end;
  finally
    DB.Free;
  end;
  QueryPerformanceMicroSeconds(EndUs);
  Result := EndUs - StartUs;
end;

procedure AllowStressMigration(const FileName: string);
var
  DB: TStressOracleDB;
begin
  DB := TStressOracleDB.Create(FileName, False, False);
  try
    DB.Exec('PRAGMA foreign_keys=ON');
    DB.Exec('PRAGMA synchronous=FULL');
    DB.Exec('BEGIN IMMEDIATE');
    DB.Exec('UPDATE TestGate SET Allowed=1 WHERE ID=1');
    Require(sqlite3_changes(DB.FDB) = 1, 'Expected exactly one updated gate');
    DB.Exec('COMMIT');
  finally
    DB.Free;
  end;
end;

function StressSnapshot(const FileName, Journal, Workload: string;
  Rows, Steps, Version, Allowed: Integer): TJSONObject;
var
  DB: TStressOracleDB;
  BulkDone: Boolean;
  ChainVal, TotalRows, GoodRows, PageCount, FreelistCount: Int64;
  Predicate, ExpMigId, ExpHash, BaseH: string;
  Arr, Row, SchemaArr, LedgerArr: TJSONArray;
  ExpectedNames, ActualNames: TStringList;
  I, ExpFrom: Integer;
begin
  DB := TStressOracleDB.Create(FileName, False, False);
  try
    DB.Exec('PRAGMA foreign_keys=ON');
    DB.Exec('BEGIN');
    try
      Require(DB.ScalarInt('PRAGMA application_id') = APP_ID, 'Application ID');
      Require(DB.ScalarInt('PRAGMA user_version') = Version, 'Version mismatch');
      Require(SameText(DB.ScalarStr('PRAGMA journal_mode'), Journal), 'Journal mismatch');

      Arr := DB.Rows('PRAGMA integrity_check');
      try
        RequireJson(Arr, '[["ok"]]', 'Integrity check failed');
      finally Arr.Free; end;

      Arr := DB.Rows('PRAGMA foreign_key_check');
      try
        Require(Arr.Count = 0, 'Foreign key check failed');
      finally Arr.Free; end;

      Arr := DB.Rows('SELECT * FROM Child');
      try
        RequireJson(Arr, '[[1,1]]', 'Child data mismatch');
      finally Arr.Free; end;

      Arr := DB.Rows('PRAGMA foreign_key_list(Child)');
      try
        RequireJson(Arr, '[[0,0,"Item","ItemID","ID","NO ACTION","NO ACTION","NONE"]]',
          'FK schema mismatch');
      finally Arr.Free; end;

      Arr := DB.Rows('SELECT * FROM TestGate');
      try
        RequireJson(Arr, '[[1,' + IntToStr(Allowed) + ']]', 'Gate mismatch');
      finally Arr.Free; end;

      BulkDone := (Workload = 'bulk') and (Version = 2);
      if Workload = 'chain' then ChainVal := Version - 1 else ChainVal := 0;

      Arr := DB.Rows('SELECT * FROM ChainState');
      try
        RequireJson(Arr, '[[1,' + IntToStr(ChainVal) + ']]', 'Chain counter mismatch');
      finally Arr.Free; end;

      if BulkDone then
        Predicate := 'ID BETWEEN 1 AND ' + IntToStr(Rows) +
          ' AND Payload=printf(''%0128d'',ID+1) AND Score=ID*7'
      else
        Predicate := 'ID BETWEEN 1 AND ' + IntToStr(Rows) +
          ' AND Payload=printf(''%0128d'',ID)';

      Arr := DB.Rows(RawByteString('SELECT count(*),coalesce(sum(' + Predicate + '),0) FROM Item'));
      try
        Require(Arr.Count = 1, 'Item aggregate row');
        Row := TJSONArray(Arr.Items[0]);
        TotalRows := Row.Items[0].AsInt64;
        GoodRows := Row.Items[1].AsInt64;
        Require((TotalRows = Rows) and (GoodRows = Rows), 'Item data mismatch');
      finally Arr.Free; end;

      Arr := DB.Rows('PRAGMA table_info(Item)');
      try
        if BulkDone then
          RequireJson(Arr, '[[0,"ID","INTEGER",0,null,1],[1,"Payload","TEXT",1,null,0],[2,"Score","INTEGER",1,"0",0]]',
            'Item columns (bulk done)')
        else
          RequireJson(Arr, '[[0,"ID","INTEGER",0,null,1],[1,"Payload","TEXT",1,null,0]]',
            'Item columns (baseline)');
      finally Arr.Free; end;

      Arr := DB.Rows('PRAGMA index_list(Item)');
      try
        if BulkDone then
          RequireJson(Arr, '[[0,"IX_Item_Score",1,"c",0]]', 'Index schema')
        else
          Require(Arr.Count = 0, 'Unexpected baseline index');
      finally Arr.Free; end;

      if BulkDone then
      begin
        Arr := DB.Rows('PRAGMA index_info(IX_Item_Score)');
        try
          RequireJson(Arr, '[[0,2,"Score"]]', 'Index columns');
        finally Arr.Free; end;
      end;

      SchemaArr := DB.Rows('SELECT type,name,tbl_name,rootpage,sql FROM sqlite_schema ORDER BY type,name');
      LedgerArr := nil;
      try
        ExpectedNames := TStringList.Create;
        ActualNames := TStringList.Create;
        try
          ExpectedNames.Add('ChainState');
          ExpectedNames.Add('Child');
          ExpectedNames.Add('Item');
          ExpectedNames.Add('SchemaMigration');
          ExpectedNames.Add('TestGate');
          ExpectedNames.Add('sqlite_autoindex_SchemaMigration_1');
          if BulkDone then
            ExpectedNames.Add('IX_Item_Score');
          ExpectedNames.Sort;
          for I := 0 to SchemaArr.Count - 1 do
            ActualNames.Add(TJSONArray(SchemaArr.Items[I]).Items[1].AsString);
          ActualNames.Sort;
          Require(ActualNames.Text = ExpectedNames.Text, 'Unexpected schema objects');
        finally
          ActualNames.Free;
          ExpectedNames.Free;
        end;

        LedgerArr := DB.Rows('SELECT * FROM SchemaMigration ORDER BY ToVersion');
        Require(LedgerArr.Count = Version, 'Ledger count mismatch');
        BaseH := BaseHash;
        for I := 0 to LedgerArr.Count - 1 do
        begin
          Row := TJSONArray(LedgerArr.Items[I]);
          Require(Row.Count = 7, 'Ledger column count');
          if I = 0 then
          begin
            ExpFrom := 1;
            ExpMigId := 'baseline-' + FAMILY + '-1';
            ExpHash := BaseH;
          end
          else
          begin
            ExpFrom := I;
            ExpectedStep(Workload, Rows, I, ExpMigId, ExpHash);
          end;
          Require((Row.Items[0].AsInt64 = I + 1) and
                  (Row.Items[1].AsInt64 = ExpFrom) and
                  (Row.Items[2].AsString = ExpMigId) and
                  SameText(Row.Items[3].AsString, ExpHash),
            'Ledger definition mismatch at step ' + IntToStr(I));
          Require((Row.Items[4].JSONType = jtString) and UtcStamp(Row.Items[4].AsString) and
                  (Row.Items[5].JSONType = jtNumber) and (Row.Items[5].AsInt64 >= 0) and
                  (Row.Items[6].AsString = FAMILY),
            'Ledger metadata mismatch at step ' + IntToStr(I));
        end;

        PageCount := DB.ScalarInt('PRAGMA page_count');
        FreelistCount := DB.ScalarInt('PRAGMA freelist_count');
        DB.Exec('ROLLBACK');

        Result := TJSONObject.Create;
        try
          Result.Add('version', Version);
          Result.Add('rows', TotalRows);
          Result.Add('verified_rows', GoodRows);
          Result.Add('allowed', Allowed);
          Result.Add('schema', SchemaArr);
          SchemaArr := nil;
          Result.Add('ledger', LedgerArr);
          LedgerArr := nil;
          Result.Add('chain_value', ChainVal);
          Result.Add('integrity', 'ok');
          Result.Add('foreign_keys', TJSONArray.Create);
          Result.Add('application_id', APP_ID);
          Result.Add('journal', Journal);
          Result.Add('page_count', PageCount);
          Result.Add('freelist_count', FreelistCount);
        except
          Result.Free;
          raise;
        end;
      finally
        LedgerArr.Free;
        SchemaArr.Free;
      end;
    except
      try DB.Exec('ROLLBACK'); except end;
      raise;
    end;
  finally
    DB.Free;
  end;
end;

function StressOracleRuntime: TJSONObject;
var
  DB: TStressOracleDB;
begin
  DB := TStressOracleDB.Create(':memory:', False, True);
  try
    Result := TJSONObject.Create;
    try
      Result.Add('sqlite', DB.Scalar('SELECT sqlite_version()'));
      Result.Add('sqlite_source_id', DB.Scalar('SELECT sqlite_source_id()'));
    except
      Result.Free;
      raise;
    end;
  finally
    DB.Free;
  end;
end;

end.
