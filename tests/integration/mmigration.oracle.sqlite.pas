unit mmigration.oracle.sqlite;

{$mode delphi}{$H+}

interface

uses fpjson;

function Snapshot(const FileName: string): TJSONObject;
procedure AllowMigration(const FileName: string);
function OracleRuntime: TJSONObject;

implementation

uses SysUtils, Classes, BaseUnix, ctypes;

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

procedure Require(Condition: Boolean; const MessageText: string);
begin
  if not Condition then
    raise Exception.Create(MessageText);
end;

procedure ValidateFixture(const FileName: string);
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
  Require(fpLstat(PChar(FileName), S) = 0, 'Fixture database missing');
  Require(FPS_ISREG(S.st_mode) and (S.st_uid = fpGetEUid) and
    (S.st_nlink = 1), 'Invalid fixture database');
end;

type
  TOracleConnection = class
  private
    FDB: Pointer;
    procedure CheckCode(Code: cint);
  public
    constructor Create(const FileName: string; MemoryOnly: Boolean = False);
    destructor Destroy; override;
    procedure Exec(const SQL: RawByteString);
    function Rows(const SQL: RawByteString): TJSONArray;
    function Scalar(const SQL: RawByteString): TJSONData;
  end;

constructor TOracleConnection.Create(const FileName: string; MemoryOnly: Boolean);
var Flags: cint;
begin
  inherited Create;
  Flags := SQLITE_OPEN_READWRITE;
  if MemoryOnly then
  begin
    Require(FileName = ':memory:', 'Invalid memory database');
    Flags := Flags or SQLITE_OPEN_CREATE;
  end
  else
    ValidateFixture(FileName);
  CheckCode(sqlite3_open_v2(PAnsiChar(FileName), FDB, Flags, nil));
end;

destructor TOracleConnection.Destroy;
begin
  if FDB <> nil then
    sqlite3_close(FDB);
  inherited Destroy;
end;

procedure TOracleConnection.CheckCode(Code: cint);
begin
  if Code <> SQLITE_OK then
    if FDB = nil then
      raise Exception.CreateFmt('SQLite error %d', [Code])
    else
      raise Exception.CreateFmt('SQLite error %d: %s', [Code, string(sqlite3_errmsg(FDB))]);
end;

procedure TOracleConnection.Exec(const SQL: RawByteString);
begin
  CheckCode(sqlite3_exec(FDB, PAnsiChar(SQL), nil, nil, nil));
end;

function TOracleConnection.Rows(const SQL: RawByteString): TJSONArray;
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

function TOracleConnection.Scalar(const SQL: RawByteString): TJSONData;
var R: TJSONArray;
begin
  R := Rows(SQL);
  try
    Require((R.Count = 1) and (TJSONArray(R.Items[0]).Count = 1),
      'Expected one SQL scalar');
    Result := TJSONArray(R.Items[0]).Items[0].Clone;
  finally
    R.Free;
  end;
end;

function Snapshot(const FileName: string): TJSONObject;
var DB: TOracleConnection; Cols: TJSONObject;
begin
  DB := TOracleConnection.Create(FileName);
  try
    DB.Exec('PRAGMA foreign_keys=ON');
    DB.Exec('BEGIN');
    Result := TJSONObject.Create;
    try
      Result.Add('application_id', DB.Scalar('PRAGMA application_id'));
      Result.Add('user_version', DB.Scalar('PRAGMA user_version'));
      Result.Add('journal', DB.Scalar('PRAGMA journal_mode'));
      Result.Add('schema', DB.Rows('SELECT type,name,tbl_name,rootpage,sql FROM sqlite_schema ORDER BY type,name'));
      Cols := TJSONObject.Create;
      Result.Add('columns', Cols);
      Cols.Add('Item', DB.Rows('PRAGMA table_info(Item)'));
      Cols.Add('Child', DB.Rows('PRAGMA table_info(Child)'));
      Cols.Add('TestGate', DB.Rows('PRAGMA table_info(TestGate)'));
      Cols.Add('SchemaMigration', DB.Rows('PRAGMA table_info(SchemaMigration)'));
      Result.Add('item', DB.Rows('SELECT * FROM Item ORDER BY ID'));
      Result.Add('child', DB.Rows('SELECT * FROM Child ORDER BY ID'));
      Result.Add('gate', DB.Rows('SELECT * FROM TestGate ORDER BY ID'));
      Result.Add('ledger', DB.Rows('SELECT * FROM SchemaMigration ORDER BY ToVersion'));
      Result.Add('integrity', DB.Rows('PRAGMA integrity_check'));
      Result.Add('foreign_keys', DB.Rows('PRAGMA foreign_key_check'));
      Result.Add('child_fk_definition', DB.Rows('PRAGMA foreign_key_list(Child)'));
      DB.Exec('ROLLBACK');
    except
      Result.Free;
      raise;
    end;
  finally
    DB.Free;
  end;
end;

procedure AllowMigration(const FileName: string);
var DB: TOracleConnection;
begin
  DB := TOracleConnection.Create(FileName);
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

function OracleRuntime: TJSONObject;
var DB: TOracleConnection;
begin
  DB := TOracleConnection.Create(':memory:', True);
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
