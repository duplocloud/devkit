using System.ComponentModel.DataAnnotations;
using System.Text.Json.Serialization;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;

namespace Fixture;

public abstract class ThingsBase<T> : ControllerBase
{
    [HttpGet]
    public virtual IActionResult GetAll([FromQuery] Paging request, CancellationToken ct) => Ok();

    [HttpGet("{id}")]
    public virtual IActionResult GetById(string id) => Ok();

    [HttpPatch("{id}")]
    public virtual IActionResult Patch(string id, [FromBody] T body) => Ok();
}

[ApiController]
[Route("v1/aiservicedesk/user/data/workspaces/{workspaceId}/environment/extensions/things")]
public class ThingsController : ThingsBase<Thing>
{
    public override IActionResult GetAll(Paging request, CancellationToken ct) => Ok();

    [NonAction]
    public override IActionResult Patch(string id, Thing body) => Ok();

    [HttpPatch("{id}")]
    public IActionResult Edit(string workspaceId, string id, [FromBody] ThingPatch patch) => Ok();

    [HttpPost("{id}/files")]
    public IActionResult AddFile(string workspaceId, string id, IFormFile? file) => Ok();
}

[ApiController]
[Authorize(Roles = "Administrator")]
[Route("v1/aiservicedesk/admin/extensions/fixture")]
public class AdminController : ControllerBase
{
    [HttpGet("settings")]
    public IActionResult Settings() => Ok();
}

// One method per rule for paths, parameter sources and the administrator role.
[ApiController]
[Route("v1/[controller]")]
public class RulesController : ControllerBase
{
    [HttpGet("[action]/{id:int}/{size=5}/{code:regex(^\\d{{3}}$)}/{**rest}")]
    public IActionResult CleanPath(int id, string size, string code, string? rest) => Ok();

    [HttpGet("~/v1/elsewhere")]
    public IActionResult Elsewhere() => Ok();

    [HttpGet]
    [Route("split")]
    public IActionResult Split() => Ok();

    [HttpGet("sources")]
    public IActionResult Sources(
        int count, string? text, [Required] string must, [FromQuery(Name = "q")] string? renamed, [FromQuery] List<string>? tags,
        [FromHeader(Name = "X-Trace")] string? trace, [FromServices] IServiceProvider services, Kind kind = Kind.Small) => Ok();

    [HttpPost("form")]
    public IActionResult Form([FromForm] string title, [FromForm] Upload upload, List<IFormFile> more) => Ok();

    [HttpPost("with-files")]
    public IActionResult WithFiles(Thing thing, [FromForm] List<IFormFile> files) => Ok();

    [HttpPost("shapes")]
    public IActionResult Shapes(Shapes shapes) => Ok();

    [Authorize(Roles = "Administrator,AIStudioAdmin")]
    [HttpDelete("admins")]
    public IActionResult Admins() => Ok();

    [Authorize(Roles = "Administrator,User")]
    [HttpDelete("everyone")]
    public IActionResult Everyone() => Ok();
}

public class Thing
{
    public string? Id { get; set; }
}

public class ThingPatch
{
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public long? Version { get; set; }
    public string? Status { get; set; }
    public List<string>? AssigneeEmails { get; set; }
    public Kind? Kind { get; set; }
    [JsonIgnore]
    public string? Hidden { get; set; }
    public ThingPatch? Parent { get; set; }
}

public enum Kind { Small, Big }

public class Paging
{
    public int Page { get; set; }
    public int PageSize { get; set; }
    public string? SortBy { get; set; }
    public Dictionary<string, string>? Filters { get; set; }
}

public class Upload
{
    public IFormFile? Picture { get; set; }
}

public class Shapes
{
    [JsonPropertyName("renamed_field")]
    public decimal Renamed { get; set; }
    public bool Flag { get; set; }
    public DateTimeOffset? When { get; set; }
    public Guid Key { get; set; }
    public byte[]? Bytes { get; set; }
    public Dictionary<string, Thing>? Map { get; set; }
    public System.Text.Json.Nodes.JsonObject? Node { get; set; }
    public IReadOnlyList<Thing>? Things { get; set; }
    public string ReadOnly => "";
    public string? Private { get; private set; }
}
