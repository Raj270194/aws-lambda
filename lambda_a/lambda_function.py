import json
import boto3
import logging
import os
from urllib.parse import unquote_plus

logger = logging.getLogger()
logger.setLevel(logging.INFO)

s3_client = boto3.client('s3')
sqs_client = boto3.client('sqs')

def handler(event, context):
    logger.info("Lambda triggered with event: %s", json.dumps(event, indent=2))

    try:
        record = event['Records'][0]
        bucket_name = record['s3']['bucket']['name']
        object_key = unquote_plus(record['s3']['object']['key'])

        response = s3_client.get_object(Bucket=bucket_name, Key=object_key)
        content = response['Body'].read().decode('utf-8')

        logger.info("Successfully read object content.")

        # Send message to SQS
        queue_url = os.environ['QUEUE_URL']
        message = {
            "bucket": bucket_name,
            "key": object_key,
            "content": content
        }

        sqs_client.send_message(
            QueueUrl=queue_url,
            MessageBody=json.dumps(message)
        )

        logger.info("Message sent to SQS")

        return {
            'statusCode': 200,
            'body': json.dumps(f"Successfully processed and forwarded object '{object_key}'")
        }

    except KeyError as e:
        logger.error("KeyError while parsing event: %s", str(e))
        return {
            'statusCode': 400,
            'body': json.dumps("Invalid event structure")
        }

    except Exception as e:
        logger.exception("Unexpected error occurred while processing S3 object")
        return {
            'statusCode': 500,
            'body': json.dumps("Error processing S3 object")
        }