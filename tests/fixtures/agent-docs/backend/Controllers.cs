using System.ComponentModel.DataAnnotations;
using System.Text.Json.Serialization;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.Mvc.ModelBinding;
using Microsoft.Extensions.DependencyInjection;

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
    public IActionResult WithFiles([ModelBinder(typeof(AnyBinder))] Thing thing, [FromForm] List<IFormFile> files) => Ok();

    [HttpPost("shapes")]
    public IActionResult Shapes(Shapes shapes) => Ok();

    [Authorize(Roles = "Administrator,AIStudioAdmin")]
    [HttpDelete("admins")]
    public IActionResult Admins() => Ok();

    [Authorize(Roles = "Administrator,User")]
    [HttpDelete("everyone")]
    public IActionResult Everyone() => Ok();
}

public abstract class RenamedBase<T> : ControllerBase
{
    [HttpPost]
    public virtual IActionResult Create([FromBody] T entity) => Ok();

    [HttpPut("{id}")]
    [Authorize(Roles = "Administrator")]
    public virtual IActionResult Update(string id, [FromBody] T entity) => Ok();

    [HttpGet("by-name/{value}")]
    public virtual IActionResult Find(string value) => Ok();

    [HttpGet("by-number/{value}")]
    public virtual IActionResult Find(int value) => Ok();
}

public abstract class RenamedMiddle<T> : RenamedBase<List<T>>
{
}

// C# lets an override rename parameters; ASP.NET still inherits the attributes.
[ApiController]
[Route("v1/overrides")]
public class OverridesController : RenamedMiddle<Thing>
{
    public override IActionResult Create(List<Thing> resource) => Ok();

    [HttpPut("{key}")]
    public override IActionResult Update(string key, List<Thing> resource) => Ok();

    public override IActionResult Find(int value) => Ok();
}

[ApiController]
[Route("v1/bodies")]
public class BodiesController : ControllerBase
{
    [HttpPost("marked")]
    public IActionResult Marked([FromBody] Thing body, Clock clock) => Ok();

    [HttpPost("two")]
    public IActionResult Two(Thing one, Clock two) => Ok();

    [HttpPost("body-and-file")]
    public IActionResult BodyAndFile([FromBody] Thing body, IFormFile file) => Ok();

    [HttpPost("keyed")]
    public IActionResult Keyed([FromKeyedServices("utc")] Clock clock) => Ok();

    [HttpPost("file-and-service")]
    public IActionResult FileAndService(IFormFile file, IServiceProvider services) => Ok();

    [HttpPost("object-and-file")]
    public IActionResult ObjectAndFile(Thing thing, IFormFile file) => Ok();

    [HttpPost("polymorphic")]
    public IActionResult Polymorphic(IPolymorphic shape) => Ok();

    [HttpPost("derived")]
    public IActionResult Derived(IDerived shape) => Ok();

    [HttpPost("converted")]
    public IActionResult Converted(IConverted shape) => Ok();

    [HttpPost("bound")]
    public IActionResult Bound([ModelBinder(BinderType = typeof(AnyBinder))] IBound shape) => Ok();

    [HttpPost("generic-binder")]
    public IActionResult GenericBinder([ModelBinder<AnyBinder>] Thing thing, IFormFile file) => Ok();

    [HttpPost("plain-binder")]
    public IActionResult PlainBinder([ModelBinder] Thing thing, IFormFile file) => Ok();

    [HttpPost("plain-binder-interface")]
    public IActionResult PlainBinderInterface([ModelBinder] IBound shape) => Ok();

    [HttpPost("loose-list")]
    public IActionResult LooseList(System.Collections.IList items) => Ok();

    [HttpPost("nested")]
    public IActionResult Nested(NewThing thing) => Ok();

    [HttpPost("lists")]
    public IActionResult Lists(Lists lists) => Ok();

    [HttpGet("query-list")]
    public IActionResult QueryList([FromQuery] List<Thing> things, string? text) => Ok();
}

[ApiController]
[Route("v1/matches")]
public class MatchesController : ControllerBase
{
    [HttpGet("over/{id:int}")]
    public IActionResult Over(int id) => Ok();

    [HttpGet("over/{id:guid}")]
    public IActionResult Over(Guid id) => Ok();

    [HttpGet("same")]
    [HttpGet("Same")]
    public IActionResult Same() => Ok();
}

// ASP.NET serves none of the next four.
[Route("v1/not-served/internal")]
internal class InternalController : ControllerBase
{
    [HttpGet]
    public IActionResult Get() => Ok();
}

[NonController]
[Route("v1/not-served/non-controller")]
public class SwitchedOffController : ControllerBase
{
    [HttpGet]
    public IActionResult Get() => Ok();
}

[Route("v1/not-served/open")]
public class OpenController<T> : ControllerBase
{
    [HttpGet]
    public IActionResult Get() => Ok();
}

public static class Outer
{
    [Route("v1/not-served/nested")]
    public class NestedController : ControllerBase
    {
        [HttpGet]
        public IActionResult Get() => Ok();
    }
}

public class AnyBinder : IModelBinder
{
    public Task BindModelAsync(ModelBindingContext context) => Task.CompletedTask;
}

public class Clock
{
    public string? Zone { get; set; }
}

[JsonPolymorphic]
public interface IPolymorphic
{
    string? Name { get; set; }
}

[JsonDerivedType(typeof(Derived), "derived")]
public interface IDerived
{
    string? Name { get; set; }
}

public class Derived : IDerived
{
    public string? Name { get; set; }
}

[JsonConverter(typeof(JsonStringEnumConverter))]
public interface IConverted
{
    string? Name { get; set; }
}

public interface IBound
{
    string? Name { get; set; }
}

public class NewThing
{
    public string? Name { get; set; }
    public NewSpec? Spec { get; set; }
    public List<Thing>? Parts { get; set; }
    public Dictionary<string, string>? Labels { get; set; }
}

public class NewSpec
{
    public string? Status { get; set; }
    public List<string>? Tags { get; set; }
    public ThingPatch? Deep { get; set; }
    public Labelled? Labelled { get; set; }
}

public class Labelled
{
    public Dictionary<string, string>? Labels { get; set; }
}

public class Menu : List<Menu>
{
}

public class Lists
{
    public Menu? Menu { get; set; }
    public List<List<Thing>>? Grid { get; set; }
    public KeyValuePair<string, Thing> Pair { get; set; }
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
