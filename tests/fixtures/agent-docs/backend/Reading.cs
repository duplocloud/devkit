using System.ComponentModel;
using System.Diagnostics.CodeAnalysis;
using System.Text.Json.Serialization;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;
using MongoDB.Bson;

// How ASP.NET reads names and values: JSON bodies follow the serializer, the rest follows model binding.
namespace Fixture
{
    public abstract class ReadingBase<T> : ControllerBase
    {
        [HttpPost("base-files")]
        public virtual IActionResult CreateWithFiles(
            [ModelBinder(typeof(AnyBinder), Name = "resource")] T entity, [FromForm(Name = "uploads")] List<IFormFile> files) => Ok();
    }

    [ApiController]
    [Route("v1/reading")]
    public class ReadingController : ReadingBase<JsonNames>
    {
        // Its own [FromForm] hides the name that the base gives.
        public override IActionResult CreateWithFiles(JsonNames thing, [FromForm] List<IFormFile> files) => Ok();

        [HttpGet("required")]
        public IActionResult Required(
            string text, string? maybe, [FromQuery] List<string> tags, [FromHeader(Name = "X-Trace")] string trace,
            [FromHeader(Name = "X-Maybe")] string? header, Address address, string preset = "x") => Ok();

#nullable disable
        [HttpGet("oblivious")]
        public IActionResult Oblivious(string text) => Ok();
#nullable restore

        [HttpGet("simple")]
        public IActionResult Simple(Cursor? cursor, Address? address, SpecialMoney? money, [FromQuery] List<Cursor>? more) => Ok();

        [HttpPost("bytes")]
        public IActionResult Bytes(byte[] data) => Ok();

        [HttpGet("names/{id}")]
        public IActionResult Names(
            [ModelBinder(Name = "q")] string? text, [FromQuery(Name = "f")] NamedQuery filter, [FromQuery] NamedQuery open) => Ok();

        [HttpPost("form")]
        public IActionResult Form([FromForm] FormNames thing, [FromForm(Name = "extra")] JsonNames other) => Ok();

        [HttpPost("json-in-form")]
        public IActionResult JsonInForm([FromForm, ModelBinder(typeof(AnyBinder))] JsonNames thing) => Ok();

        [HttpPost("generic-binder")]
        public IActionResult GenericBinder([ModelBinder<AnyBinder>(Name = "part")] Thing thing, IFormFile file) => Ok();

        [HttpPost("members")]
        public IActionResult Members(Members members) => Ok();

        [HttpPost("enums")]
        public IActionResult Enums(Enums enums) => Ok();

        [HttpPost("own-enum")]
        public IActionResult OwnEnum(OwnEnum value) => Ok();

        [HttpPost("bson")]
        public IActionResult Bson(BsonHolder holder) => Ok();
    }

    public abstract class RouteOriginal : ControllerBase
    {
        [HttpGet("original")]
        public virtual IActionResult Read() => Ok();

        [HttpGet("[action]")]
        [ActionName("from-base")]
        public virtual IActionResult Inherited() => Ok();
    }

    public abstract class RouteBetween : RouteOriginal
    {
        [HttpGet("between")]
        public override IActionResult Read() => Ok();
    }

    [ApiController]
    [Route("v1/routes")]
    public class RoutesController : RouteBetween
    {
        public override IActionResult Read() => Ok();

        public override IActionResult Inherited() => Ok();

        [HttpGet("[action]")]
        [ActionName("KeptAsync")]
        public IActionResult Renamed() => Ok();

        [HttpGet("[action]")]
        public IActionResult CutAsync() => Ok();
    }

    public readonly record struct Cursor(int Value)
    {
        public static bool TryParse(string? text, out Cursor cursor)
        {
            cursor = default;
            return true;
        }
    }

    public class Address
    {
        public string? Street { get; set; }

        public static bool TryParse(string? text, IFormatProvider? format, [NotNullWhen(true)] out Address? address)
        {
            address = new Address();
            return true;
        }
    }

    [TypeConverter(typeof(StringConverter))]
    public class Money
    {
        public decimal Amount { get; set; }
    }

    public class SpecialMoney : Money
    {
    }

    public class JsonNames
    {
        [JsonPropertyName("renamed_id")]
        public string? Id { get; set; }
        [JsonIgnore]
        public string? Hidden { get; set; }
        public Cursor At { get; set; }
    }

    public class NamedQuery
    {
        [JsonPropertyName("ignored_here")]
        public string? Sort { get; set; }
        [ModelBinder(Name = "max")]
        public int Limit { get; set; }
    }

    public class FormNames
    {
        [JsonPropertyName("ignored_here")]
        public string? Title { get; set; }
        [FromForm(Name = "given_name")]
        public string? Name { get; set; }
        [JsonIgnore]
        public Kind Kind { get; set; }
        public JsonNames? Inner { get; set; }
        [JsonInclude]
        public string? NotBound { get; private set; }
    }

    public class Members
    {
        public Filled? Filled { get; set; }
        public TwoConstructors? TwoConstructors { get; set; }
        public Chosen? Chosen { get; set; }
        public Included? Included { get; set; }
        public PlainStruct Struct { get; set; }
    }

    public class Filled(string name, int size)
    {
        [JsonPropertyName("full_name")]
        public string Name { get; } = name;
        public int Size { get; } = size;
        public string Computed => Name + Size;
    }

    // The serializer uses the constructor without parameters, so Name cannot be filled.
    public class TwoConstructors
    {
        public TwoConstructors() { }
        public TwoConstructors(string name) => Name = name;

        public string? Name { get; }
        public string? Open { get; set; }
    }

    public class Chosen
    {
        public Chosen() { }
        [JsonConstructor]
        private Chosen(string name) => Name = name;

        public string? Name { get; }
    }

    public class IncludedBase
    {
        [JsonInclude]
        private string? Private { get; set; }
    }

    public class Included : IncludedBase
    {
        [JsonInclude]
        public string? Kept { get; private set; }
        public string? Dropped { get; internal set; }
        [JsonInclude]
        public string? Field;
    }

    public struct PlainStruct(string name)
    {
        public string Name { get; } = name;
        public int Open { get; set; }
    }

    [JsonConverter(typeof(JsonStringEnumConverter))]
    public enum Level
    {
        Low,
        [JsonStringEnumMemberName("very-high")]
        High,
    }

    public enum Code { Ok = 200, Missing = 404 }

    public class Enums
    {
        public Code Code { get; set; }
        public Level Level { get; set; }
        public List<Level>? Levels { get; set; }
        [JsonConverter(typeof(JsonStringEnumConverter))]
        public Code? ByProperty { get; set; }
        [JsonConverter(typeof(JsonStringEnumConverter<Code>))]
        public Code ByGeneric { get; set; }
    }

    public class OwnEnum
    {
        [JsonConverter(typeof(CodeConverter))]
        public Code Code { get; set; }
    }

    public class CodeConverter : JsonStringEnumConverter
    {
    }

    public class BsonHolder
    {
        public BsonDocument? Document { get; set; }
        public BsonValue? Value { get; set; }
    }
}

// Only the full names count, so the fixture needs neither the MongoDB package nor .NET 9.
namespace MongoDB.Bson
{
    public class BsonValue
    {
        public bool IsNull { get; set; }
    }

    public class BsonDocument : BsonValue, IEnumerable<BsonValue>
    {
        public IEnumerator<BsonValue> GetEnumerator() => Enumerable.Empty<BsonValue>().GetEnumerator();
        System.Collections.IEnumerator System.Collections.IEnumerable.GetEnumerator() => GetEnumerator();
    }
}

#if !NET9_0_OR_GREATER
namespace System.Text.Json.Serialization
{
    [AttributeUsage(AttributeTargets.Field)]
    public class JsonStringEnumMemberNameAttribute(string name) : Attribute
    {
        public string Name { get; } = name;
    }
}
#endif
