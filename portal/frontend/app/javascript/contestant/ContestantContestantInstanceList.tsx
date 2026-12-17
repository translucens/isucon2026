import { ApiError, ApiClient } from "../ApiClient";

import React, { useEffect, useState } from "react";

import { ContestantInstanceStatus } from "../ContestantInstanceStatus";
import type { GetCurrentSessionResponse } from "../../../proto/isuxportal/services/common/me_pb";
import type { ContestantInstance } from "../../../proto/isuxportal/resources/contestant_instance_pb";

export interface Props {
  session: GetCurrentSessionResponse;
  client: ApiClient;
}

const serverNames: Record<string, string> = {
  "1": "asia1",
  "2": "europe1",
  "3": "america1",
  "4": "asia2",
};

export const ContestantContestantInstanceList: React.FC<Props> = ({ session, client }) => {
  const [template, setTemplate] = useState("");
  const [copiedURL, setCopiedURL] = useState("");
  useEffect(() => {
    (async () => {
      const res = await client.getCloudFormation();
      setTemplate(res.template);
    })();
  }, []);

  const previewURL = session.routerPublicIpv4Address ? `http://${session.routerPublicIpv4Address}:8080` : "";

  const templateBase64 = `data:text/plain,${encodeURIComponent(template)}`;

  const renderRow = (ci: ContestantInstance) => {
    return (
      <tr key={ci.id.toString()}>
        <td>{serverNames[ci.number.toString()] ?? ci.number.toString()}</td>
        <td>
          {ci.publicIpv4Address}
          <SmallCopyButton content={ci.publicIpv4Address} />
        </td>
        <td>
          {ci.privateIpv4Address}
          <SmallCopyButton content={ci.privateIpv4Address} />
        </td>
        <td>
          <ContestantInstanceStatus status={ci.status} />
        </td>
        <td>
          <code>ssh isucon@{ci.publicIpv4Address}</code>
          <SmallCopyButton content={`ssh isucon@${ci.publicIpv4Address}`} />
        </td>
      </tr>
    );
  };
  return (
    <>
      <header>
        <h1 className="title is-1">サーバーリスト</h1>
      </header>

      <table className="table">
        <thead>
          <tr>
            <th>name</th>
            <th>Public IPv4</th>
            <th>Private IPv4</th>
            <th>Status</th>
            <th>SSH Command Example</th>
          </tr>
        </thead>

        <tbody>{(session.contestantInstances || []).map((ci) => renderRow(ci))}</tbody>
      </table>

      <section className="my-5" aria-labelledby="router-preview-title">
        <header>
          <h1 id="router-preview-title" className="title is-1">
            ルーター IP
          </h1>
        </header>
        {previewURL ? (
          <div className="content">
            <ul>
              <li>
                IPアドレス: <code aria-label="ルーターIPアドレス">{session.routerPublicIpv4Address}</code>
              </li>
              <li>
                表示確認用 URL:{" "}
                <a href={previewURL} target="_blank" rel="noopener noreferrer" aria-label="表示確認用URL">
                  {previewURL}
                </a>
                <button
                  className="button is-small ml-2"
                  aria-label="URLをコピー"
                  onClick={async () => {
                    await navigator.clipboard.writeText(previewURL);
                    setCopiedURL(previewURL);
                  }}
                >
                  <span className="material-icons-outlined is-size-6" aria-hidden="true">
                    content_copy
                  </span>
                </button>
                <span className="is-size-7 ml-2" role="status">
                  {copiedURL === previewURL ? "コピーしました" : ""}
                </span>
              </li>
            </ul>
          </div>
        ) : (
          <p>未登録（ルーターの登録後に、表示確認用のURLが表示されます。）</p>
        )}
      </section>

      {true && (
        <>
          <header>
            <h1 className="title is-1">Terraform テンプレート</h1>
          </header>
          <p className="my-1">
            このテンプレートはチームごとに固有のものなので<b>共有厳禁</b>です。
          </p>
          <a
            className={`button is-info ${template === "" ? "is-loading" : ""}`}
            href={templateBase64}
            download="contest.tf"
          >
            Terraform テンプレートをダウンロード
          </a>

          <article className="message mt-4">
            <div className="message-header">
              <p>ダウンロード後の手順</p>
            </div>
            <div className="message-body">
              <ol className="content ml-4">
                <li>
                  <a href="https://console.cloud.google.com/?cloudshell=true" target="_blank" rel="noopener noreferrer">
                    Google Cloud コンソール（Cloud Shell）
                  </a>{" "}
                  を開き、競技用の Google Cloud プロジェクトを選択する。
                </li>
                <li>
                  Cloud Shell 上で作業ディレクトリを作成し、ダウンロードした <code>contest.tf</code> をアップロードする。
                </li>
                <li>
                  Cloud Shell で以下を実行し、競技環境を作成する（<code>&lt;PROJECT_ID&gt;</code> はご自身のプロジェクト ID に置き換えてください）。
                  <pre>
                    <code>{`terraform init\nterraform apply -var="project_id=<PROJECT_ID>"`}</code>
                  </pre>
                </li>
                <li>
                  <code>terraform apply</code> の完了から約5分後にインスタンスが起動し、このページのサーバーリストでインスタンスが確認できるようになります。
                </li>
              </ol>
            </div>
          </article>
        </>
      )}
    </>
  );
};

const SmallCopyButton = ({ content }: { content: string }) => {
  const onClick = async (event: React.MouseEvent<HTMLButtonElement>) => {
    event.preventDefault();
    await navigator.clipboard.writeText(content);
  };

  return (
    <button className="button is-small ml-2" onClick={onClick}>
      <span className="material-icons-outlined is-size-6">content_copy</span>
    </button>
  );
};
