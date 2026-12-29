///|
/// JSON-RPC 2.0 request identifier (number, string, or null).
#derive(Debug, Eq)
pub(all) enum RpcId {
  NumId(Int64)
  StrId(String)
  NullId
}

///|
/// Convert an `RpcId` back into a `Json` value for response serialization.
pub fn RpcId::to_json_value(self : RpcId) -> Json {
  match self {
    NumId(n) => Json::number(n.to_double())
    StrId(s) => Json::string(s)
    NullId => Json::null()
  }
}

///|
/// Parsed JSON-RPC 2.0 request or notification envelope.
#derive(Debug, Eq)
pub(all) struct RpcRequest {
  id : RpcId?
  method_name : String
  params : Json?
}

///|
/// Standard JSON-RPC 2.0 error codes.
pub const ERR_PARSE : Int32 = -32700

///|
pub const ERR_INVALID_REQUEST : Int32 = -32600

///|
pub const ERR_METHOD_NOT_FOUND : Int32 = -32601

///|
pub const ERR_INVALID_PARAMS : Int32 = -32602

///|
pub const ERR_INTERNAL : Int32 = -32603

///|
/// Encode a JSON-RPC 2.0 success response as compact single-line JSON.
pub fn encode_result(id : RpcId, result : Json) -> String {
  let obj : Map[String, Json] = {
    "jsonrpc": Json::string("2.0"),
    "id": id.to_json_value(),
    "result": result,
  }
  Json::object(obj).stringify()
}

///|
/// Encode a JSON-RPC 2.0 error response as compact single-line JSON.
pub fn encode_error(
  id : RpcId,
  code : Int32,
  message : String,
  data? : Json,
) -> String {
  let err_obj : Map[String, Json] = {
    "code": Json::number(code.to_double()),
    "message": Json::string(message),
  }
  if data is Some(d) {
    err_obj["data"] = d
  }
  let obj : Map[String, Json] = {
    "jsonrpc": Json::string("2.0"),
    "id": id.to_json_value(),
    "error": Json::object(err_obj),
  }
  Json::object(obj).stringify()
}

///|
/// Parse one JSON-RPC 2.0 message line.
/// Returns `Ok(RpcRequest)` or `Err(encoded_error_json)`.
pub fn parse_rpc_request(line : String) -> Result[RpcRequest, String] {
  let parsed = @json.parse(line) catch {
    err => return Err(encode_error(NullId, ERR_PARSE, "Parse error: \{err}"))
  }
  guard parsed is Object(obj) else {
    return Err(
      encode_error(NullId, ERR_INVALID_REQUEST, "Request must be a JSON object"),
    )
  }
  let id_opt : RpcId? = match obj.get("id") {
    None => None
    Some(Json::Null) => Some(NullId)
    Some(Json::Number(n, ..)) => Some(NumId(n.to_int64()))
    Some(Json::String(s)) => Some(StrId(s))
    Some(_) =>
      return Err(
        encode_error(
          NullId,
          ERR_INVALID_REQUEST,
          "Field 'id' must be number, string, or null",
        ),
      )
  }
  let reply_id = id_opt.unwrap_or(NullId)
  match obj.get("jsonrpc") {
    Some(Json::String("2.0")) => ()
    _ =>
      return Err(
        encode_error(
          reply_id,
          ERR_INVALID_REQUEST,
          "Field 'jsonrpc' must equal \"2.0\"",
        ),
      )
  }
  guard obj.get("method") is Some(Json::String(method_name)) else {
    return Err(
      encode_error(
        reply_id,
        ERR_INVALID_REQUEST,
        "Field 'method' must be a string",
      ),
    )
  }
  Ok({ id: id_opt, method_name, params: obj.get("params"), })
}
