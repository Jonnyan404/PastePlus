using PastePlus.Core.Models;

namespace PastePlus.Core.Storage;

public sealed partial class HistoryStore
{
    public IReadOnlyList<TodoRecord> Todos()
    {
        lock (_gate)
        {
            ThrowIfDisposed();
            using var command = Command("SELECT id,title,detail,is_completed,category_path,external_link,priority,due_date,source_record_id,created_at FROM todos ORDER BY is_completed ASC,created_at DESC");
            using var reader = command.ExecuteReader();
            var result = new List<TodoRecord>();
            while (reader.Read()) result.Add(new TodoRecord
            {
                Id = Guid.Parse(reader.GetString(0)), Title = reader.GetString(1), Detail = reader.GetString(2), Completed = reader.GetBoolean(3), Category = reader.GetString(4),
                Link = reader.IsDBNull(5) ? null : reader.GetString(5), Priority = reader.GetString(6), Due = reader.IsDBNull(7) ? null : UnixTime.FromSeconds(reader.GetDouble(7)),
                SourceId = reader.IsDBNull(8) ? null : Guid.Parse(reader.GetString(8)), Created = UnixTime.FromSeconds(reader.GetDouble(9)),
            });
            return result;
        }
    }

    public void SaveTodo(TodoRecord todo)
    {
        if (string.IsNullOrWhiteSpace(todo.Title) || todo.Title.Length > 10000 || todo.Priority is not ("low" or "normal" or "high")) throw new ArgumentException("待办标题或优先级无效");
        lock (_gate)
        {
            ThrowIfDisposed();
            InTransaction(() =>
            {
                Execute("INSERT INTO todos(id,title,detail,is_completed,category_path,external_link,priority,due_date,source_record_id,created_at) VALUES($id,$title,$detail,$completed,$category,$link,$priority,$due,$source,$created) ON CONFLICT(id) DO UPDATE SET title=excluded.title,detail=excluded.detail,is_completed=excluded.is_completed,category_path=excluded.category_path,external_link=excluded.external_link,priority=excluded.priority,due_date=excluded.due_date",
                    ("$id", Key(todo.Id)), ("$title", todo.Title.Trim()), ("$detail", todo.Detail), ("$completed", todo.Completed ? 1 : 0), ("$category", string.IsNullOrWhiteSpace(todo.Category) ? "最近待办" : todo.Category.Trim()),
                    ("$link", todo.Link), ("$priority", todo.Priority), ("$due", todo.Due is { } due ? UnixTime.ToSeconds(due) : null), ("$source", todo.SourceId is { } source ? Key(source) : null), ("$created", UnixTime.ToSeconds(todo.Created)));
                RecordChange();
            });
            MaybeBackup();
        }
    }

    public IReadOnlyList<QrRecord> QrCodes()
    {
        lock (_gate)
        {
            ThrowIfDisposed();
            using var command = Command("SELECT id,content,image_path,source_record_id,created_at FROM qr_codes ORDER BY created_at DESC");
            using var reader = command.ExecuteReader(); var result = new List<QrRecord>();
            while (reader.Read()) result.Add(new(Guid.Parse(reader.GetString(0)), reader.GetString(1), reader.GetString(2), reader.IsDBNull(3) ? null : Guid.Parse(reader.GetString(3)), UnixTime.FromSeconds(reader.GetDouble(4))));
            return result;
        }
    }

    public void SaveQr(QrRecord record)
    {
        if (string.IsNullOrWhiteSpace(record.Content) || !IsValidFileName(record.ImagePath))
            throw new ArgumentException("二维码内容或路径无效");
        lock (_gate)
        {
            ThrowIfDisposed();
            InTransaction(() =>
            {
                Execute(
                    "INSERT INTO qr_codes(id,content,image_path,source_record_id,created_at) VALUES($id,$content,$path,$source,$created) " +
                    "ON CONFLICT(id) DO UPDATE SET content=excluded.content,image_path=excluded.image_path,source_record_id=excluded.source_record_id,created_at=excluded.created_at",
                    ("$id", Key(record.Id)), ("$content", record.Content), ("$path", record.ImagePath), ("$source", record.SourceId is { } source ? Key(source) : null), ("$created", UnixTime.ToSeconds(record.Created)));
                RecordChange();
            });
            MaybeBackup();
        }
    }

    private static bool IsValidFileName(string? fileName) =>
        !string.IsNullOrWhiteSpace(fileName)
        && fileName is not ("." or "..")
        && !fileName.Any(char.IsWhiteSpace)
        && fileName.IndexOfAny(['/', '\\']) < 0
        && Path.GetFileName(fileName) == fileName;

    public void DeleteUtility(Guid id, bool qr)
    {
        lock (_gate)
        {
            ThrowIfDisposed();
            InTransaction(() => { Execute(qr ? "DELETE FROM qr_codes WHERE id=$id" : "DELETE FROM todos WHERE id=$id", ("$id", Key(id))); RecordChange(); });
            MaybeBackup();
        }
    }
}
